defmodule Athena.Surveys.QuestionsTest do
  @moduledoc """
  Question management: dense ordering, type changes, and the rule cleanup that
  has to happen alongside both.
  """
  use Athena.DataCase, async: true

  import Athena.Factory

  alias Athena.Surveys

  alias Athena.Surveys.{
    BranchClause,
    BranchCondition,
    Flow,
    SurveyAnswer,
    SurveyBranch,
    SurveyQuestion
  }

  defp positions(survey_id) do
    survey_id |> Surveys.list_questions() |> Enum.map(& &1.position)
  end

  defp ids(survey_id) do
    survey_id |> Surveys.list_questions() |> Enum.map(& &1.id)
  end

  describe "adding" do
    test "questions append in order with dense positions" do
      survey = insert(:survey)

      {:ok, _} = Surveys.add_question(survey, :scale)
      {:ok, _} = Surveys.add_question(survey, :open_text)
      {:ok, _} = Surveys.add_question(survey, :single_choice)

      assert positions(survey.id) == [0, 1, 2]
    end

    test "a new question is immediately valid and answerable" do
      survey = insert(:survey)

      for type <- Surveys.QuestionTypes.all() do
        assert {:ok, question} = Surveys.add_question(survey, type)
        assert question.config != %{}
        assert question.body["type"] == "doc"
      end
    end

    test "with after_id it is inserted below that question, not at the end" do
      survey = insert(:survey)
      {:ok, first} = Surveys.add_question(survey, :scale)
      {:ok, last} = Surveys.add_question(survey, :numeric)

      {:ok, inserted} = Surveys.add_question(survey, :open_text, %{"after_id" => first.id})

      assert ids(survey.id) == [first.id, inserted.id, last.id]
      assert positions(survey.id) == [0, 1, 2]
    end

    test "a question inserted into a page inherits that page" do
      survey = insert(:survey)
      {:ok, first} = Surveys.add_question(survey, :scale)
      insert(:survey_question, survey: survey, page: 1, position: 1)

      {:ok, inserted} = Surveys.add_question(survey, :numeric, %{"after_id" => first.id})

      # Otherwise a question added mid-survey would step over a page break and
      # appear on the wrong screen.
      assert inserted.page == first.page
    end

    test "an after_id from another survey is ignored rather than honoured" do
      survey = insert(:survey)
      stranger = insert(:survey_question, survey: insert(:survey))
      {:ok, _first} = Surveys.add_question(survey, :scale)

      {:ok, appended} = Surveys.add_question(survey, :numeric, %{"after_id" => stranger.id})

      assert appended.position == 1
    end

    test "a new question lands on the last page" do
      survey = insert(:survey)
      insert(:survey_question, survey: survey, page: 2, position: 0)

      {:ok, question} = Surveys.add_question(survey, :scale)

      assert question.page == 2
    end
  end

  describe "updating" do
    test "a question's survey and position are not updatable here" do
      survey = insert(:survey)
      other = insert(:survey)
      question = insert(:survey_question, survey: survey, position: 0)

      {:ok, updated} =
        Surveys.update_question(question, %{
          "required" => true,
          "survey_id" => other.id,
          "position" => 99
        })

      assert updated.required
      assert updated.survey_id == survey.id
      assert updated.position == 0
    end

    test "an invalid config is refused and the stored one is untouched" do
      survey = insert(:survey)
      question = insert(:survey_question, survey: survey, type: :scale)

      assert {:error, _} =
               Surveys.update_question(question, %{"config" => %{"min" => 9, "max" => 1}})

      assert Repo.reload!(question).config["max"] == 5
    end
  end

  describe "changing a question's type" do
    test "replaces the config with the new type's defaults" do
      survey = insert(:survey)
      question = insert(:survey_question, survey: survey, type: :scale)

      {:ok, changed} = Surveys.change_question_type(question, :single_choice)

      assert changed.type == :single_choice
      assert length(changed.config["options"]) == 2
      refute Map.has_key?(changed.config, "min")
    end

    test "deletes rules that test the question, since they can never match again" do
      survey = insert(:survey)
      q1 = insert(:survey_question, survey: survey, type: :scale, position: 0)
      q2 = insert(:survey_question, survey: survey, type: :scale, position: 1)

      {:ok, _rule} =
        Surveys.add_branch(survey, q1, %{
          "action" => "goto_question",
          "target_question_id" => q2.id,
          "condition" => %{
            "logic" => "and",
            "clauses" => [%{"question_id" => q1.id, "op" => "lte", "value" => %{"number" => 2}}]
          }
        })

      assert Repo.aggregate(SurveyBranch, :count) == 1

      {:ok, _} = Surveys.change_question_type(q1, :open_text)

      assert Repo.aggregate(SurveyBranch, :count) == 0
    end

    test "deletes rules that merely target the question too" do
      survey = insert(:survey)
      q1 = insert(:survey_question, survey: survey, type: :scale, position: 0)
      q2 = insert(:survey_question, survey: survey, type: :scale, position: 1)
      q3 = insert(:survey_question, survey: survey, type: :scale, position: 2)

      {:ok, _} =
        Surveys.add_branch(survey, q1, %{
          "action" => "goto_question",
          "target_question_id" => q3.id,
          "condition" => %{
            "logic" => "and",
            "clauses" => [%{"question_id" => q1.id, "op" => "gte", "value" => %{"number" => 4}}]
          }
        })

      {:ok, _} = Surveys.change_question_type(q3, :open_text)

      assert Repo.aggregate(SurveyBranch, :count) == 0
      assert Repo.get(SurveyQuestion, q2.id)
    end
  end

  describe "deleting" do
    test "closes the gap so positions stay dense" do
      survey = insert(:survey)
      {:ok, _a} = Surveys.add_question(survey, :scale)
      {:ok, b} = Surveys.add_question(survey, :scale)
      {:ok, _c} = Surveys.add_question(survey, :scale)

      {:ok, _} = Surveys.delete_question(b)

      assert positions(survey.id) == [0, 1]
    end

    test "takes its own rules with it and drops rules aimed at it" do
      survey = insert(:survey)
      q1 = insert(:survey_question, survey: survey, type: :scale, position: 0)
      q2 = insert(:survey_question, survey: survey, type: :scale, position: 1)

      {:ok, _own} =
        Surveys.add_branch(survey, q1, %{
          "action" => "end_survey",
          "condition" => %{
            "logic" => "and",
            "clauses" => [%{"question_id" => q1.id, "op" => "lte", "value" => %{"number" => 1}}]
          }
        })

      {:ok, _aimed} =
        Surveys.add_branch(survey, q2, %{
          "action" => "goto_question",
          "target_question_id" => q1.id,
          "condition" => %{
            "logic" => "and",
            "clauses" => [%{"question_id" => q2.id, "op" => "gte", "value" => %{"number" => 4}}]
          }
        })

      {:ok, _} = Surveys.delete_question(q1)

      assert Repo.aggregate(SurveyBranch, :count) == 0
    end

    test "answers to a deleted question go with it" do
      survey = insert(:survey, status: :published)
      question = insert(:survey_question, survey: survey, type: :scale)
      course = insert(:course)

      {:ok, response} =
        Surveys.get_or_start_response(survey, insert(:account), %{course_id: course.id})

      {:ok, _} = Surveys.save_answer(response, question, %{"number" => 3})

      {:ok, _} = Surveys.delete_question(question)

      assert Surveys.list_answers(response.id) == []
    end
  end

  describe "duplicating" do
    test "inserts the copy immediately after the original" do
      survey = insert(:survey)
      {:ok, a} = Surveys.add_question(survey, :scale)
      {:ok, c} = Surveys.add_question(survey, :open_text)

      {:ok, copy} = Surveys.duplicate_question(a)

      assert ids(survey.id) == [a.id, copy.id, c.id]
      assert positions(survey.id) == [0, 1, 2]
    end

    test "regenerates option ids so the copy's answers cannot be confused" do
      survey = insert(:survey)
      {config, original_ids} = choice_config(["A", "B"])
      question = insert(:survey_question, survey: survey, type: :single_choice, config: config)

      {:ok, copy} = Surveys.duplicate_question(question)

      copied_ids = Enum.map(copy.config["options"], & &1["id"])

      assert length(copied_ids) == 2
      assert Enum.map(copy.config["options"], & &1["text"]) == ["A", "B"]
      refute Enum.any?(copied_ids, &(&1 in original_ids))
    end

    test "regenerates matrix row ids, which are answer keys" do
      survey = insert(:survey)
      row_id = Ecto.UUID.generate()

      question =
        insert(:survey_question,
          survey: survey,
          type: :multi_scale,
          config: %{
            "rows" => [%{"id" => row_id, "text" => "Pace"}],
            "min" => 1,
            "max" => 5,
            "step" => 1
          }
        )

      {:ok, copy} = Surveys.duplicate_question(question)

      assert [%{"id" => copied_row}] = copy.config["rows"]
      refute copied_row == row_id
    end
  end

  describe "move_question/2" do
    setup do
      survey = insert(:survey)

      questions =
        for type <- [:scale, :open_text, :numeric] do
          {:ok, question} = Surveys.add_question(survey, type)
          question
        end

      %{survey: survey, questions: questions}
    end

    test "moves one place up and down", ctx do
      [a, b, c] = ctx.questions

      {:ok, _} = Surveys.move_question(b, :up)
      assert ids(ctx.survey.id) == [b.id, a.id, c.id]

      {:ok, _} = Surveys.move_question(Surveys.get_question(b.id), :down)
      assert ids(ctx.survey.id) == [a.id, b.id, c.id]
    end

    test "a question deleted from under the call is a no-op, not a crash", ctx do
      [a, _b, _c] = ctx.questions
      {:ok, _} = Surveys.delete_question(a)

      # The stale struct is still in the caller's hands - a second tab, or a
      # click that raced a delete.
      assert {:ok, questions} = Surveys.move_question(a, :down)
      assert length(questions) == 2
    end

    test "at an edge it is a no-op rather than an error", ctx do
      [a, _b, c] = ctx.questions

      # Kept alongside drag-and-drop because dragging needs a mouse and a
      # steady hand, and reordering a survey should not.
      {:ok, _} = Surveys.move_question(a, :up)
      {:ok, _} = Surveys.move_question(c, :down)

      assert ids(ctx.survey.id) == Enum.map(ctx.questions, & &1.id)
      assert positions(ctx.survey.id) == [0, 1, 2]
    end
  end

  describe "reordering" do
    setup do
      survey = insert(:survey)
      {:ok, a} = Surveys.add_question(survey, :scale)
      {:ok, b} = Surveys.add_question(survey, :open_text)
      {:ok, c} = Surveys.add_question(survey, :single_choice)

      %{survey: survey, a: a, b: b, c: c}
    end

    test "applies the given order densely", ctx do
      {:ok, _} = Surveys.reorder_questions(ctx.survey.id, [ctx.c.id, ctx.a.id, ctx.b.id])

      assert ids(ctx.survey.id) == [ctx.c.id, ctx.a.id, ctx.b.id]
      assert positions(ctx.survey.id) == [0, 1, 2]
    end

    test "a question left out of a stale drag keeps its place at the end", ctx do
      # A browser that had not yet seen `c` sends only two ids; `c` must not
      # lose its position.
      {:ok, _} = Surveys.reorder_questions(ctx.survey.id, [ctx.b.id, ctx.a.id])

      assert ids(ctx.survey.id) == [ctx.b.id, ctx.a.id, ctx.c.id]
      assert positions(ctx.survey.id) == [0, 1, 2]
    end

    test "ids from another survey are ignored", ctx do
      stranger = insert(:survey_question, survey: insert(:survey))

      {:ok, _} = Surveys.reorder_questions(ctx.survey.id, [stranger.id, ctx.c.id])

      assert ids(ctx.survey.id) == [ctx.c.id, ctx.a.id, ctx.b.id]
    end

    test "a repeated id does not duplicate a position", ctx do
      {:ok, _} = Surveys.reorder_questions(ctx.survey.id, [ctx.b.id, ctx.b.id, ctx.a.id])

      assert positions(ctx.survey.id) == [0, 1, 2]
      assert ids(ctx.survey.id) == [ctx.b.id, ctx.a.id, ctx.c.id]
    end
  end

  describe "page-aware layout" do
    setup do
      survey = insert(:survey)

      questions =
        for page <- [0, 0, 0, 1, 1, 2] do
          {:ok, question} = Surveys.add_question(survey, :scale, %{"page" => page})
          question
        end

      %{survey: survey, questions: questions}
    end

    test "dragging changes only the moved question's page and keeps every page contiguous", ctx do
      [a, b, c, d, e, f] = ctx.questions
      {:ok, moved} = Surveys.move_question_to_page(b, 1, 1)
      assert Enum.map(moved, & &1.id) == [a.id, c.id, d.id, b.id, e.id, f.id]
      assert Enum.map(moved, & &1.page) == [0, 0, 1, 1, 1, 2]
      assert Enum.map(moved, & &1.position) == Enum.to_list(0..5)
      assert Surveys.get_question(b.id).page == 1
      {:ok, restored} = Surveys.move_question_to_page(b, 0, 1)
      assert Enum.map(restored, & &1.id) == Enum.map(ctx.questions, & &1.id)
      assert Enum.map(restored, & &1.code) == Enum.map(ctx.questions, & &1.code)
      assert Enum.map(restored, & &1.config) == Enum.map(ctx.questions, & &1.config)
    end

    test "gutter arrows also update page membership at a boundary", ctx do
      [a, b, c, d, e, f] = ctx.questions
      {:ok, moved} = Surveys.move_question(d, :up)
      assert Enum.map(moved, & &1.id) == [a.id, b.id, d.id, c.id, e.id, f.id]
      assert Enum.map(moved, & &1.page) == [0, 0, 0, 0, 1, 2]
    end

    test "legacy reorders cannot interleave pages and can repair an existing interleaving", ctx do
      [a, b, c, d, e, f] = ctx.questions

      for {question, position} <- Enum.with_index([a, d, b, e, c, f]) do
        question |> Ecto.Changeset.change(position: position) |> Repo.update!()
      end

      {:ok, repaired} =
        Surveys.reorder_questions(ctx.survey.id, [a.id, d.id, b.id, e.id, c.id, f.id])

      assert Enum.map(repaired, & &1.id) == Enum.map(ctx.questions, & &1.id)
      assert Enum.map(repaired, & &1.page) == [0, 0, 0, 1, 1, 2]
    end

    test "splitting the middle of a page shifts later page targets but retains their questions",
         ctx do
      [a, b, c, _d, _e, f] = ctx.questions

      rule =
        insert(:survey_branch,
          survey: ctx.survey,
          question: a,
          action: :goto_page,
          target_page: 2,
          condition: %BranchCondition{
            clauses: [%BranchClause{question_id: a.id, op: :answered, value: %{}}]
          }
        )

      {:ok, first} = Surveys.add_page_break(ctx.survey, b.id)
      assert first.id == c.id
      questions = Surveys.list_questions(ctx.survey.id)
      assert Enum.map(questions, & &1.id) == Enum.map(ctx.questions, & &1.id)
      assert Enum.map(questions, & &1.page) == [0, 0, 1, 2, 2, 3]
      assert Surveys.get_branch(rule.id).target_page == 3
      assert List.last(questions).id == f.id
      flow = Surveys.load_flow(ctx.survey)
      assert Flow.next_page(flow, 0, %{}) == {:page, 1}

      assert Flow.next_page(flow, 0, %{{a.id, ""} => %SurveyAnswer{value_numeric: 1.0}}) ==
               {:page, 3}

      assert Enum.map(Flow.questions_on_page(flow, 3), & &1.id) == [f.id]
    end

    test "a break at an existing boundary inserts a new page instead of merging with the next",
         ctx do
      [_a, _b, c, d, _e, _f] = ctx.questions
      {:ok, inserted} = Surveys.add_page_break(ctx.survey, c.id)
      assert inserted.type == :open_text
      assert inserted.page == 1
      assert Surveys.get_question(d.id).page == 2
      assert Enum.map(Surveys.list_questions(ctx.survey.id), & &1.page) == [0, 0, 0, 1, 2, 2, 3]
    end

    test "invalid destination or anchor leaves the layout unchanged", ctx do
      [first | _] = ctx.questions
      foreign = insert(:survey_question)
      assert {:error, :page_not_found} = Surveys.move_question_to_page(first, 99, 0)
      assert {:error, :question_not_found} = Surveys.add_page_break(ctx.survey, foreign.id)

      assert Enum.map(Surveys.list_questions(ctx.survey.id), &{&1.id, &1.page}) ==
               Enum.map(ctx.questions, &{&1.id, &1.page})
    end

    test "a page targeted by a rule cannot lose its last question", ctx do
      [a, _b, _c, _d, _e, f] = ctx.questions

      rule =
        insert(:survey_branch,
          survey: ctx.survey,
          question: a,
          action: :goto_page,
          target_page: 2
        )

      assert {:error, :page_in_use} = Surveys.move_question_to_page(f, 0, 0)
      assert Surveys.get_question(f.id).page == 2
      assert Surveys.get_branch(rule.id).target_page == 2
    end

    test "context-level layout writes are refused once a respondent has started", ctx do
      insert(:survey_response, survey: ctx.survey)
      [first | _] = ctx.questions
      assert {:error, :locked} = Surveys.move_question_to_page(first, 1, 0)
      assert {:error, :locked} = Surveys.add_page_break(ctx.survey, first.id)
      assert {:error, :locked} = Surveys.reorder_questions(ctx.survey.id, [])

      assert Enum.map(Surveys.list_questions(ctx.survey.id), & &1.id) ==
               Enum.map(ctx.questions, & &1.id)
    end
  end
end
