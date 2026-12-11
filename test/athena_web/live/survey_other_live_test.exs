defmodule AthenaWeb.SurveyOtherLiveTest do
  use AthenaWeb.ConnCase, async: true
  import Athena.Factory
  import Phoenix.LiveViewTest
  alias Athena.Surveys

  setup %{conn: conn} do
    user =
      insert(:account,
        role:
          insert(:role,
            permissions: ["surveys.read", "surveys.create", "surveys.update", "surveys.publish"]
          )
      )

    conn = init_test_session(conn, %{"account_id" => user.id})
    {:ok, survey} = Surveys.create_survey(user, %{"title" => "Other validation"})
    {config, ids} = choice_config(["A", "B", "C"])

    config =
      Map.merge(config, %{
        "other_allowed" => true,
        "other_code" => "CUSTOM",
        "min_select" => 1,
        "max_select" => 3
      })

    {:ok, question} = Surveys.add_question(survey, :multiple_choice, %{"config" => config})
    {:ok, tail} = Surveys.add_question(survey, :open_text)
    %{conn: conn, user: user, survey: survey, question: question, tail: tail, ids: ids}
  end

  test "player retains invalid edits, shows errors, and blocks navigation and submission", ctx do
    {:ok, survey} = Surveys.publish_survey(ctx.survey)
    course = insert(:course)
    section = insert(:section, course: course)
    block = insert(:block, section: section, type: :survey, content: %{"survey_id" => survey.id})
    insert(:enrollment, account_id: ctx.user.id, course_id: course.id, status: :active)
    {:ok, view, _} = live(ctx.conn, ~p"/learn/courses/#{course.id}/play/#{section.id}")
    view |> element("#survey-start-#{block.id}") |> render_click()
    view |> element("#survey-next-#{block.id}") |> render_click()
    assert has_element?(view, "#survey-errors-#{ctx.question.id}")
    refute has_element?(view, "#survey-question-#{ctx.tail.id}")

    render_change(view, "survey_answer", %{
      "question_id" => ctx.question.id,
      "value" => %{"choice_ids" => ["other"], "other_text" => " "}
    })

    assert has_element?(view, "#survey-errors-#{ctx.question.id}", "specify")
    assert has_element?(view, "#survey-question-#{ctx.question.id} input[value=other][checked]")
    [a, b, _] = ctx.ids
    valid = %{"choice_ids" => [a, b], "other_text" => "My custom answer"}
    render_change(view, "survey_answer", %{"question_id" => ctx.question.id, "value" => valid})
    refute has_element?(view, "#survey-errors-#{ctx.question.id}")
    assert has_element?(view, "#survey-question-#{ctx.question.id} input[value=other][checked]")
    invalid = %{"choice_ids" => ctx.ids, "other_text" => "Fourth"}
    render_change(view, "survey_answer", %{"question_id" => ctx.question.id, "value" => invalid})
    assert has_element?(view, "#survey-errors-#{ctx.question.id}", "at most 3")
    view |> element("#survey-next-#{block.id}") |> render_click()
    assert has_element?(view, "#survey-question-#{ctx.question.id}")
    assert [response] = Surveys.list_responses(survey.id)
    assert [saved] = Surveys.list_answers(response.id)
    assert saved.value_choice_ids == [a, b, "other"]

    render_change(view, "survey_answer", %{"question_id" => ctx.question.id, "value" => valid})
    view |> element("#survey-next-#{block.id}") |> render_click()
    # A late invalid autosave must also prevent final submission.
    render_change(view, "survey_answer", %{"question_id" => ctx.question.id, "value" => invalid})
    view |> element("#survey-next-#{block.id}") |> render_click()
    view |> element("#survey-submit-#{block.id}") |> render_click()
    assert has_element?(view, "#survey-question-#{ctx.question.id}")
    assert [%{status: :in_progress}] = Surveys.list_responses(survey.id)
    render_change(view, "survey_answer", %{"question_id" => ctx.question.id, "value" => valid})
    view |> element("#survey-next-#{block.id}") |> render_click()
    view |> element("#survey-next-#{block.id}") |> render_click()
    view |> element("#survey-submit-#{block.id}") |> render_click()
    assert [%{status: :completed}] = Surveys.list_responses(survey.id)
  end

  test "preview uses the same Other and count validation as the player", ctx do
    {:ok, _} = Surveys.update_survey(ctx.survey, %{"settings" => %{"pagination" => "by_page"}})
    {:ok, view, _} = live(ctx.conn, ~p"/studio/surveys/#{ctx.survey.id}/builder")
    view |> element("#start-preview") |> render_click()
    view |> element("#preview-start") |> render_click()
    view |> element("#preview-next") |> render_click()
    assert has_element?(view, "#preview-screen #survey-errors-#{ctx.question.id}")

    render_change(view, "preview_answer", %{
      "question_id" => ctx.question.id,
      "value" => %{"choice_ids" => ["other"]}
    })

    assert has_element?(view, "#preview-screen #survey-errors-#{ctx.question.id}", "specify")

    render_change(view, "preview_answer", %{
      "question_id" => ctx.question.id,
      "value" => %{"choice_ids" => ctx.ids, "other_text" => "Fourth"}
    })

    view |> element("#preview-next") |> render_click()
    refute has_element?(view, "#preview-finished")

    render_change(view, "preview_answer", %{
      "question_id" => ctx.question.id,
      "value" => %{"choice_ids" => [], "other_text" => "Only this"}
    })

    assert has_element?(view, "#preview-screen input[value=other][checked]")
    view |> element("#preview-next") |> render_click()
    assert has_element?(view, "#preview-finished")
    assert Surveys.list_responses(ctx.survey.id) == []
  end
end
