defmodule Athena.Repo.Migrations.RemoveCourseTitleUniqueIndex do
  use Ecto.Migration

  @moduledoc """
  Removes the uniqueness constraint on `courses.title`.

  Titles are now free-form (any value allowed), while `code` carries the
  unique constraint (nullable).  The partial unique index on title is
  dropped so that duplicate titles can coexist.
  """

  def up do
    drop_if_exists index(:courses, [:title], name: :courses_title_index)
  end

  def down do
    create unique_index(:courses, [:title],
             name: :courses_title_index,
             where: "deleted_at IS NULL"
           )
  end
end
