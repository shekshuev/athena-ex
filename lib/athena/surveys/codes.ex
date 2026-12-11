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
    if Enum.all?(entries, &is_map/1), do: assign_missing(entries), else: entries
  end

  defp assign_missing(entries) do
    entries =
      Enum.map(entries, fn entry ->
        Map.new(entry, fn {key, value} -> {to_string(key), value} end)
      end)

    used = Enum.map(entries, &integer_code(&1["code"])) |> Enum.reject(&is_nil/1)
    next = Enum.max([0 | used]) + 1

    {entries, _next} =
      Enum.map_reduce(entries, next, fn entry, n ->
        if Map.has_key?(entry, "code") and not is_nil(entry["code"]) do
          {Map.update!(entry, "code", &normalize_code/1), n}
        else
          {Map.put(entry, "code", to_string(n)), n + 1}
        end
      end)

    entries
  end

  def validate_config(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  def validate_config(changeset) do
    config = Ecto.Changeset.get_field(changeset, :config) || %{}

    Enum.reduce(@lists, changeset, fn key, acc ->
      codes = Enum.map(List.wrap(config[key]), & &1["code"])

      if Enum.any?(codes, &is_nil/1) or length(codes) != length(Enum.uniq(codes)) do
        Ecto.Changeset.add_error(acc, :config, "#{key}: codes must be present and unique")
      else
        acc
      end
    end)
    |> validate_reserved(config)
  end

  defp validate_reserved(changeset, %{"yes_code" => code, "no_code" => code}),
    do: Ecto.Changeset.add_error(changeset, :config, "yes and no codes must differ")

  defp validate_reserved(changeset, %{"other_allowed" => true} = config) do
    if is_nil(config["other_code"]) or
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
    |> Enum.with_index(1)
    |> Map.new(fn {entry, n} -> {entry["id"], to_string(entry["code"] || n)} end)
  end

  defp normalize_code(code) when is_integer(code), do: to_string(code)
  defp normalize_code(code) when is_binary(code), do: String.trim(code)
  defp normalize_code(code), do: code

  defp integer_code(code) when is_integer(code), do: code

  defp integer_code(code) when is_binary(code) do
    case Integer.parse(code) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp integer_code(_code), do: nil
end
