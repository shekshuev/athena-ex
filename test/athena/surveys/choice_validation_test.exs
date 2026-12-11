defmodule Athena.Surveys.ChoiceValidationTest do
  use Athena.DataCase, async: true
  import Athena.Factory
  alias Athena.Surveys
  alias Athena.Surveys.AnswerParams

  setup do
    survey = insert(:survey, status: :published)
    {config, ids} = choice_config(["A", "B", "C"])

    config =
      Map.merge(config, %{
        "min_select" => 1,
        "max_select" => 3,
        "other_allowed" => true,
        "other_code" => "WRITE_IN"
      })

    question = insert(:survey_question, survey: survey, type: :multiple_choice, config: config)
    response = insert(:survey_response, survey: survey)
    %{survey: survey, question: question, response: response, ids: ids}
  end

  test "Other is one selection, and typing its text selects it", ctx do
    [a, b, _] = ctx.ids

    {:ok, answer} =
      Surveys.save_answer(ctx.response, ctx.question, %{
        "choice_ids" => [a, b],
        "other_text" => "  My answer  "
      })

    assert answer.value_choice_ids == [a, b, "other"]
    assert answer.value_text == "My answer"

    {:ok, answer} =
      Surveys.save_answer(ctx.response, ctx.question, %{
        "choice_ids" => [],
        "other_text" => "Only this"
      })

    assert answer.value_choice_ids == ["other"]
  end

  test "a fourth selection including Other is rejected without overwriting the valid answer",
       ctx do
    [a | _] = ctx.ids
    {:ok, _} = Surveys.save_answer(ctx.response, ctx.question, %{"choice_ids" => [a]})

    assert {:error, changeset} =
             Surveys.save_answer(ctx.response, ctx.question, %{
               "choice_ids" => ctx.ids,
               "other_text" => "Fourth"
             })

    assert errors_on(changeset).value == ["Choose at most 3 answers."]
    assert [saved] = Surveys.list_answers(ctx.response.id)
    assert saved.value_choice_ids == [a]
  end

  test "minimum and nonblank Other are enforced on the server", ctx do
    assert {:error, changeset} =
             Surveys.save_answer(ctx.response, ctx.question, %{"choice_ids" => []})

    assert "Choose at least 1 answers." in errors_on(changeset).value

    for text <- ["", "   ", nil] do
      assert {:error, changeset} =
               Surveys.save_answer(ctx.response, ctx.question, %{
                 "choice_ids" => ["other"],
                 "other_text" => text
               })

      assert "Please specify your other answer." in errors_on(changeset).value
    end

    assert Surveys.list_answers(ctx.response.id) == []
  end

  test "duplicate ids do not satisfy the minimum and unknown ids are rejected", ctx do
    [a | _] = ctx.ids
    question = %{ctx.question | config: Map.put(ctx.question.config, "min_select", 2)}
    assert {:error, _} = Surveys.save_answer(ctx.response, question, %{"choice_ids" => [a, a]})

    assert {:error, _} =
             Surveys.save_answer(ctx.response, ctx.question, %{
               "choice_ids" => [Ecto.UUID.generate()]
             })
  end

  test "Other cannot be submitted when the author did not enable it", ctx do
    question = %{ctx.question | config: Map.put(ctx.question.config, "other_allowed", false)}

    assert {:error, _} =
             Surveys.save_answer(ctx.response, question, %{
               "choice_ids" => [],
               "other_text" => "Forged"
             })
  end

  test "single-choice text selects Other instead of an ordinary option", ctx do
    [a | _] = ctx.ids
    question = %{ctx.question | type: :single_choice}

    {:ok, answer} =
      Surveys.save_answer(ctx.response, question, %{"choice_id" => a, "other_text" => "Custom"})

    assert answer.value_choice_ids == ["other"]

    assert {:error, _} =
             Surveys.save_answer(ctx.response, question, %{
               "choice_id" => "other",
               "other_text" => " "
             })

    assert AnswerParams.cast(:single_choice, %{"choice_id" => a, "other_text" => "  "}) == %{
             "choice_id" => a
           }
  end

  test "all answer codes are manual, including Other and yes/no", ctx do
    for type <- [
          :single_choice,
          :multiple_choice,
          :dichotomous,
          :ranking,
          :multi_scale,
          :matching
        ] do
      {:ok, question} = Surveys.add_question(ctx.survey, type)
      assert {:error, :missing_answer_codes} = Surveys.publish_survey(ctx.survey)
      refute Athena.Surveys.Codes.complete?(question)
      refute question.config["other_code"]
      refute question.config["yes_code"]
      refute question.config["no_code"]
    end
  end
end
