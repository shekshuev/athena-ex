defmodule Athena.Repo.Migrations.ScopeCourseCodesByType do
  use Ecto.Migration

  def change do
    drop unique_index(:courses, [:code], where: "code IS NOT NULL")
    create unique_index(:courses, [:type, :code], where: "code IS NOT NULL")
  end
end
