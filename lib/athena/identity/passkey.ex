defmodule Athena.Identity.Passkey do
  @moduledoc false

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "account_passkeys" do
    field :account_id, :binary_id
    field :credential_id, :binary, redact: true
    field :public_key, :binary, redact: true
    field :name, :string
    field :sign_count, :integer
    field :last_used_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end
end
