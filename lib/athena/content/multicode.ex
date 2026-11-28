defmodule Athena.Content.Multicode do
  @moduledoc "A collection of ordinary code challenges sharing one prompt."
  use Ecto.Schema
  import Ecto.Changeset

  alias Athena.Content.CodeChallenge
  alias Athena.Execution.LanguageConfig

  @primary_key false
  @derive {Jason.Encoder,
           only: [:body, :render_prompt_as_image, :active_language, :languages, :test_cases]}
  embedded_schema do
    field :body, :map, default: %{}
    field :render_prompt_as_image, :boolean, default: false
    field :active_language, :string, default: "python3"
    field :languages, :map, default: %{}
    field :test_cases, {:array, :map}, default: []
  end

  @variant_fields ~w(initial_code solution_code time_limit memory_limit)

  def changeset(schema, attrs) do
    attrs = normalize_editor(attrs)

    schema
    |> cast(attrs, [:body, :render_prompt_as_image, :active_language, :languages, :test_cases])
    |> validate_inclusion(:active_language, language_ids())
    |> validate_variants()
    |> validate_shared_cases()
  end

  defp normalize_editor(attrs) do
    language = attrs["active_language"] || "python3"
    variants = attrs["languages"] || %{}
    updates = Map.take(attrs, @variant_fields)

    variants =
      if is_map(variants) and map_size(updates) > 0 do
        Map.update(variants, language, updates, fn
          variant when is_map(variant) -> Map.merge(variant, updates)
          other -> other
        end)
      else
        variants
      end

    attrs
    |> Map.put("languages", variants)
    |> Map.put("test_cases", editor_test_cases(shared_test_cases(attrs)))
  end

  defp validate_variants(changeset) do
    variants = get_field(changeset, :languages) || %{}

    Enum.reduce(variants, changeset, fn {language, attrs}, changeset ->
      if language in language_ids() and is_map(attrs) do
        validate_variant(changeset, language, attrs)
      else
        add_error(changeset, :languages, "contains an unsupported programming language")
      end
    end)
  end

  defp validate_variant(changeset, language, attrs) do
    cs =
      CodeChallenge.changeset(
        %CodeChallenge{},
        Map.put(Map.take(attrs, @variant_fields), "language", language)
      )

    if cs.valid? do
      update_change_or_put(changeset, language, Map.take(encode_changes(cs), @variant_fields))
    else
      add_error(changeset, :languages, "#{language}: invalid code settings")
    end
  end

  defp validate_shared_cases(changeset) do
    cases = get_field(changeset, :test_cases) || []

    validation_cases =
      Enum.map(cases, fn tc ->
        if tc["expected_output"] in [nil, ""],
          do: Map.put(tc, "expected_output", "__unfinished__"),
          else: tc
      end)

    cs = CodeChallenge.changeset(%CodeChallenge{}, %{"test_cases" => validation_cases})

    if cs.valid? do
      normalized =
        Enum.zip_with(encode_changes(cs)["test_cases"], cases, fn tc, raw ->
          tc
          |> Map.put("id", raw["id"] || Ecto.UUID.generate())
          |> Map.put("expected_output", raw["expected_output"] || "")
        end)

      put_change(changeset, :test_cases, normalized)
    else
      add_error(changeset, :test_cases, "contains invalid test cases")
    end
  end

  defp encode_changes(changeset),
    do: changeset |> apply_changes() |> Jason.encode!() |> Jason.decode!()

  # Legacy blocks stored a separate suite per language. Prefer the author's
  # selected suite when valid, then use the first valid suite in language order.
  # Preserve unfinished rows when none of the suites are ready.
  defp shared_test_cases(%{"test_cases" => cases}), do: cases

  defp shared_test_cases(%{"languages" => variants} = content) when is_map(variants) do
    suites =
      [content["active_language"] | language_ids()]
      |> Enum.map(&variants[&1])
      |> Enum.flat_map(fn
        %{"test_cases" => [_ | _] = cases} -> [cases]
        _ -> []
      end)

    Enum.find(suites, &valid_cases?/1) || List.first(suites, [])
  end

  defp shared_test_cases(_), do: []

  defp valid_cases?([_ | _] = cases),
    do: CodeChallenge.changeset(%CodeChallenge{}, %{"test_cases" => cases}).valid?

  defp valid_cases?(_), do: false

  # Empty rows are authoring drafts; readiness uses the unmodified CodeChallenge
  # changeset, so they cannot expose a language or reach execution.
  defp editor_test_cases(cases) when is_list(cases), do: cases

  defp editor_test_cases(cases) when is_map(cases) do
    cases |> Enum.sort_by(fn {key, _} -> Integer.parse(key) end) |> Enum.map(&elem(&1, 1))
  end

  defp editor_test_cases(_), do: [%{"expected_output" => 42}]

  defp update_change_or_put(changeset, language, attrs) do
    put_change(
      changeset,
      :languages,
      Map.put(get_field(changeset, :languages) || %{}, language, attrs)
    )
  end

  def language_ids,
    do: LanguageConfig.options() |> Enum.map(&elem(&1, 1)) |> Enum.reject(&(&1 == "sql"))

  def options(content, author? \\ false) do
    variants = content["languages"] || %{}

    cases = if author?, do: [], else: shared_test_cases(content)

    Enum.filter(LanguageConfig.options(), fn {_label, language} ->
      language != "sql" and
        if author?,
          do: Map.has_key?(variants, language),
          else: ready?(language, variants[language], cases)
    end)
  end

  defp ready?(language, attrs, cases) when is_map(attrs) do
    solution = attrs["solution_code"] || ""

    cs =
      CodeChallenge.changeset(
        %CodeChallenge{},
        attrs
        |> Map.take(@variant_fields)
        |> Map.merge(%{"language" => language, "test_cases" => cases})
      )

    language in language_ids() and is_binary(solution) and String.trim(solution) != "" and
      is_list(cases) and cases != [] and cs.valid?
  end

  defp ready?(_, _, _), do: false

  def selected(content, answer \\ nil, author? \\ false) do
    requested = if author?, do: content["active_language"], else: answer_language(answer)
    ids = Enum.map(options(content, author?), &elem(&1, 1))
    if requested in ids, do: requested, else: List.first(ids)
  end

  defp answer_language(%{content: content}), do: answer_language(content)
  defp answer_language(%{} = answer), do: answer["language"]
  defp answer_language(_), do: nil

  def variant(content, language) do
    defaults =
      %CodeChallenge{language: language || "python3"} |> Jason.encode!() |> Jason.decode!()

    defaults
    |> Map.merge(Map.take(Map.get(content["languages"] || %{}, language, %{}), @variant_fields))
    |> Map.put("test_cases", shared_test_cases(content))
    |> Map.merge(Map.take(content, ~w(body render_prompt_as_image)))
    |> Map.put("language", language || "python3")
  end

  def editor_content(%{"languages" => _} = content) do
    language = selected(content, nil, true) || content["active_language"] || "python3"
    Map.merge(content, variant(content, language))
  end

  def editor_content(content), do: content

  def project(%{type: :multicode} = block, answer, author?) do
    language = selected(block.content, answer, author?)
    %{block | type: :code, content: variant(block.content, language)}
  end

  def project(block, _, _), do: block

  def answer(block, params, existing, select? \\ false) do
    existing = draft_content(existing)
    previous = existing["language"]
    language = answer_language_param(params) || previous || selected(block.content)
    code = get_in(params, ["answer", "code"]) || params["code"] || ""
    {active, drafts} = update_language_drafts(block, existing, language, code, select?)

    code =
      Map.get_lazy(drafts, active, fn -> variant(block.content, active)["initial_code"] || "" end)

    %{"type" => "multicode", "language" => active, "code" => code, "language_drafts" => drafts}
  end

  defp draft_content(content) when content in [nil, false], do: %{}
  defp draft_content(%{__struct__: _, content: content}), do: content || %{}
  defp draft_content(content), do: content

  defp answer_language_param(params),
    do: get_in(params, ["answer", "language"]) || params["language"]

  defp update_language_drafts(block, existing, language, code, select?) do
    previous = existing["language"]
    drafts = existing["language_drafts"] || %{}
    drafts = put_language_draft(drafts, previous, existing["code"] || "")

    if select? do
      {language, put_language_draft(drafts, previous || selected(block.content), code)}
    else
      {previous || language, Map.put(drafts, language, code)}
    end
  end

  defp put_language_draft(drafts, language, code) when language not in [nil, false],
    do: Map.put(drafts, language, code)

  defp put_language_draft(drafts, _language, _code), do: drafts

  def available?(content, language) do
    ready?(language, get_in(content, ["languages", language]), shared_test_cases(content))
  end

  def challenge(content, language) do
    if available?(content, language) do
      {:ok,
       Ecto.Changeset.apply_changes(
         CodeChallenge.changeset(%CodeChallenge{}, variant(content, language))
       )}
    else
      {:error, :unavailable_language}
    end
  end
end
