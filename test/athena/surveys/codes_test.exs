defmodule Athena.Surveys.CodesTest do
  use Athena.DataCase, async: true

  import Athena.Factory
  alias Athena.Surveys

  setup do
    owner = insert(:account)
    {:ok, survey} = Surveys.create_survey(owner, %{"title" => "Coded survey"})
    %{survey: survey, owner: owner}
  end

  test "question and answer codes survive reordering, relabelling and duplication", ctx do
    {:ok, first} = Surveys.add_question(ctx.survey, :single_choice)
    assert Enum.all?(first.config["options"], &is_nil(&1["code"]))

    options =
      first.config["options"]
      |> Enum.with_index(1)
      |> Enum.map(fn {item, n} -> Map.put(item, "code", to_string(n)) end)

    {:ok, first} =
      Surveys.update_question(first, %{"config" => Map.put(first.config, "options", options)})

    {:ok, second} = Surveys.add_question(ctx.survey, :open_text)
    assert first.code == "Q1"
    assert second.code == "Q2"
    assert Enum.map(first.config["options"], & &1["code"]) == ["1", "2"]

    {:ok, _} = Surveys.reorder_questions(ctx.survey.id, [second.id, first.id])
    assert Enum.map(Surveys.list_questions(ctx.survey.id), & &1.code) == ["Q2", "Q1"]

    [a, b] = first.config["options"]

    {:ok, edited} =
      Surveys.update_question(first, %{
        "config" => Map.put(first.config, "options", [b, Map.put(a, "text", "Renamed")])
      })

    assert Enum.map(edited.config["options"], & &1["code"]) == ["2", "1"]
    {:ok, copy} = Surveys.duplicate_question(edited)
    assert copy.code == "Q3"
    assert Enum.map(copy.config["options"], & &1["code"]) == ["2", "1"]
    refute hd(copy.config["options"])["id"] == b["id"]
  end

  test "codes are editable but cannot be blank or ambiguous", ctx do
    {:ok, first} = Surveys.add_question(ctx.survey, :single_choice)
    {:ok, second} = Surveys.add_question(ctx.survey, :numeric)
    {:ok, first} = Surveys.update_question(first, %{"code" => "AGE"})
    assert first.code == "AGE"
    assert {:error, _} = Surveys.update_question(second, %{"code" => "AGE"})
    assert {:error, _} = Surveys.update_question(first, %{"code" => ""})
    assert {:error, _} = Surveys.update_question(first, %{"code" => "not a variable"})

    [a, b] = first.config["options"]

    config =
      Map.put(first.config, "options", [Map.put(a, "code", "SAME"), Map.put(b, "code", "SAME")])

    assert {:error, _} = Surveys.update_question(first, %{"config" => config})
    config = Map.put(first.config, "options", [Map.put(a, "code", ""), b])
    assert {:ok, _} = Surveys.update_question(first, %{"config" => config})
    assert {:error, :missing_answer_codes} = Surveys.publish_survey(ctx.survey)
  end

  test "a newly added option stays uncoded until the author supplies its code", ctx do
    {:ok, question} = Surveys.add_question(ctx.survey, :multiple_choice)
    [a, b] = question.config["options"]
    a = Map.put(a, "code", "10")
    b = Map.put(b, "code", "2")

    config =
      Map.put(question.config, "options", [a, b, %{"id" => Ecto.UUID.generate(), "text" => "New"}])

    {:ok, question} = Surveys.update_question(question, %{"config" => config})
    assert Enum.map(question.config["options"], & &1["code"]) == ["10", "2", nil]
  end

  test "coded exports use variable codes and numeric answer codes while keeping labels", ctx do
    {:ok, choice} = Surveys.add_question(ctx.survey, :single_choice, %{"code" => "REGION"})
    [a, b] = choice.config["options"]

    {:ok, choice} =
      Surveys.update_question(choice, %{
        "config" => Map.put(choice.config, "options", [Map.put(a, "code", "urban"), b])
      })

    response = insert(:survey_response, survey: ctx.survey)
    {:ok, _} = Surveys.save_answer(response, choice, %{"choice_id" => a["id"]})

    table = Surveys.export_wide(ctx.survey.id, coded: true)
    assert List.last(table.headers) == "REGION"
    assert List.last(hd(table.rows)) == "urban"
    long = Surveys.export_long(ctx.survey.id)
    row = Map.new(Enum.zip(long.headers, hd(long.rows)))
    assert row["question_code"] == "REGION"
    assert row["value_code"] == "urban"
    assert row["value_label"] == a["text"]
    assert row["value_choice_ids"] == a["id"]
  end

  test "multiple choice, rankings and matching export one numeric column per coded item", ctx do
    for type <- [:multiple_choice, :ranking, :matching] do
      {:ok, survey} = Surveys.create_survey(ctx.owner, %{"title" => "Export #{type}"})
      {:ok, question} = Surveys.add_question(survey, type)
      key = %{multiple_choice: "options", ranking: "items", matching: "pairs"}[type]

      entries =
        question.config[key]
        |> Enum.with_index(1)
        |> Enum.map(fn {item, n} -> Map.put(item, "code", to_string(n)) end)

      {:ok, question} =
        Surveys.update_question(question, %{"config" => Map.put(question.config, key, entries)})

      [a, b] = question.config[key]
      response = insert(:survey_response, survey: survey)

      value =
        case type do
          :multiple_choice -> %{"choice_ids" => [b["id"]]}
          :ranking -> %{"choice_ids" => [b["id"], a["id"]]}
          :matching -> %{"pairs" => %{a["id"] => b["id"], b["id"] => a["id"]}}
        end

      {:ok, _} = Surveys.save_answer(response, question, value)
      table = Surveys.export_wide(survey.id, coded: true)
      row = hd(table.rows)
      data = Map.new(Enum.zip(table.headers, row))
      expected = %{multiple_choice: {0, 1}, ranking: {2, 1}, matching: {"2", "1"}}[type]
      assert {data["#{question.code}.1"], data["#{question.code}.2"]} == expected
    end
  end

  test "new survey versions retain codes and rich messages", ctx do
    {:ok, question} = Surveys.add_question(ctx.survey, :single_choice, %{"code" => "MOOD"})

    {:ok, survey} =
      Surveys.update_survey(ctx.survey, %{
        "welcome" => tiptap_doc("Welcome"),
        "thank_you" => tiptap_doc("Thank you")
      })

    {:ok, copy} = Surveys.duplicate_as_version(survey, ctx.owner)
    assert copy.welcome == survey.welcome
    assert copy.thank_you == survey.thank_you
    assert [copied] = Surveys.list_questions(copy.id)
    assert copied.code == "MOOD"
    assert copied.config == question.config
  end
end
