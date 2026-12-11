defmodule Athena.Repo.Migrations.UseTextSurveyAnswerCodes do
  use Ecto.Migration

  def up do
    for key <- ~w(options rows items pairs) do
      execute("""
      UPDATE survey_questions q SET config = jsonb_set(config, '{#{key}}', (
        SELECT jsonb_agg(
          CASE WHEN entry->>'code' IS NOT NULL
            THEN jsonb_set(entry, '{code}', to_jsonb(entry->>'code'))
            ELSE entry END ORDER BY n)
        FROM jsonb_array_elements(q.config->'#{key}') WITH ORDINALITY AS entries(entry, n)
      ))
      WHERE jsonb_typeof(config->'#{key}') = 'array' AND jsonb_array_length(config->'#{key}') > 0
      """)
    end

    for key <- ~w(yes_code no_code other_code) do
      execute("""
      UPDATE survey_questions SET config = jsonb_set(config, '{#{key}}', to_jsonb(config->>'#{key}'))
      WHERE config->>'#{key}' IS NOT NULL
      """)
    end
  end

  def down do
    # Codes are JSON metadata. Keep author-entered strings rather than lose them on rollback.
    :ok
  end
end
