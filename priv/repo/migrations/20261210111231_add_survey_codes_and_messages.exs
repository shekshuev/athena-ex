defmodule Athena.Repo.Migrations.AddSurveyCodesAndMessages do
  use Ecto.Migration

  def up do
    alter table(:surveys) do
      add :welcome, :map
      add :thank_you, :map
    end

    alter table(:survey_questions) do
      add :code, :string
    end

    execute("""
    WITH numbered AS (
      SELECT id, row_number() OVER (PARTITION BY survey_id ORDER BY position, inserted_at, id) AS n
      FROM survey_questions
    )
    UPDATE survey_questions q SET code = 'Q' || numbered.n FROM numbered WHERE q.id = numbered.id
    """)

    for key <- ~w(options rows items pairs) do
      execute("""
      UPDATE survey_questions q
      SET config = jsonb_set(config, '{#{key}}', (
        SELECT jsonb_agg(entry || jsonb_build_object('code', n) ORDER BY n)
        FROM jsonb_array_elements(q.config->'#{key}') WITH ORDINALITY AS entries(entry, n)
      ))
      WHERE jsonb_typeof(config->'#{key}') = 'array' AND jsonb_array_length(config->'#{key}') > 0
      """)
    end

    alter table(:survey_questions) do
      modify :code, :string, null: false
    end

    create unique_index(:survey_questions, [:survey_id, :code])
  end

  def down do
    drop unique_index(:survey_questions, [:survey_id, :code])

    alter table(:survey_questions) do
      remove :code
    end

    alter table(:surveys) do
      remove :welcome
      remove :thank_you
    end
  end
end
