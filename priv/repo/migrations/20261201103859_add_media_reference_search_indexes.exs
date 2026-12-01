defmodule Athena.Repo.Migrations.AddMediaReferenceSearchIndexes do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    # pg_trgm is already installed by AddSearchIndexesToProfiles.
    for table <- [:blocks, :library_blocks, :submissions] do
      create index(table, ["(content::text) gin_trgm_ops"],
               name: :"#{table}__media_reference_trgm__idx",
               using: :gin,
               concurrently: true
             )
    end
  end
end
