defmodule Athena.Surveys.Codes do
  @moduledoc "Stable analysis codes, independent of question positions and internal answer ids."

  @lists ~w(options rows items pairs)

  def normalize_config(config) when is_map(config) do
    config = Map.new(config, fn {key, value} -> {to_string(key), value} end)

    config =
      Enum.reduce(~w(yes_code no_code other_code), config, fn key, acc ->
        if Map.has_key?(acc, key), do: Map.update!(acc, key, &normalize_code/1), else: acc
      end)

    Enum.reduce(@lists, config, fn key, acc ->
      case acc[key] do
        entries when is_list(entries) ->
          Map.put(acc, key, normalize_entries(entries))

        _ ->
          acc
      end
    end)
  end

  def normalize_config(config), do: config

  defp normalize_entries(entries) do
    Enum.map(entries, &normalize_entry/1)
  end

  defp normalize_entry(entry) when is_map(entry),
    do:
      Map.new(entry, fn {key, value} ->
        {to_string(key), if(to_string(key) == "code", do: normalize_code(value), else: value)}
      end)

  defp normalize_entry(entry), do: entry

  def validate_config(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  def validate_config(changeset) do
    config = Ecto.Changeset.get_field(changeset, :config) || %{}

    Enum.reduce(@lists, changeset, fn key, acc ->
      codes = config[key] |> List.wrap() |> Enum.map(& &1["code"]) |> Enum.reject(&blank?/1)

      if length(codes) != length(Enum.uniq(codes)) do
        Ecto.Changeset.add_error(acc, :config, "#{key}: codes must be unique")
      else
        acc
      end
    end)
    |> validate_reserved(config)
  end

  defp validate_reserved(changeset, %{"yes_code" => code, "no_code" => code})
       when is_binary(code),
       do: Ecto.Changeset.add_error(changeset, :config, "yes and no codes must differ")

  defp validate_reserved(changeset, %{"other_allowed" => true} = config) do
    if not blank?(config["other_code"]) and
         Enum.any?(config["options"] || [], &(&1["code"] == config["other_code"])) do
      Ecto.Changeset.add_error(changeset, :config, "other code must differ from option codes")
    else
      changeset
    end
  end

  defp validate_reserved(changeset, _config), do: changeset

  def question_code(question), do: question.code || "Q#{question.position + 1}"

  def entry_codes(question, key) do
    question.config
    |> Map.get(key, [])
    |> List.wrap()
    |> Enum.reject(&blank?(&1["code"]))
    |> Map.new(fn entry -> {entry["id"], entry["code"]} end)
  end

  def complete?(question) do
    config = question.config

    lists_complete =
      Enum.all?(@lists, fn key -> Enum.all?(List.wrap(config[key]), &(not blank?(&1["code"]))) end)

    lists_complete and reserved_complete?(question)
  end

  defp reserved_complete?(%{type: :dichotomous, config: config}),
    do: not blank?(config["yes_code"]) and not blank?(config["no_code"])

  defp reserved_complete?(%{config: %{"other_allowed" => true} = config}),
    do: not blank?(config["other_code"])

  defp reserved_complete?(_question), do: true

  defp blank?(code), do: is_nil(code) or code == ""

  defp normalize_code(code) when is_integer(code), do: to_string(code)
  defp normalize_code(code) when is_binary(code), do: String.trim(code)
  defp normalize_code(code), do: code
end
