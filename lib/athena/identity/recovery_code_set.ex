defmodule Athena.Identity.RecoveryCodeSet do
  @moduledoc false

  use Ecto.Schema

  @primary_key false
  schema "account_recovery_codes" do
    field :account_id, :binary_id, primary_key: true
    field :code_digests, {:array, :binary}, redact: true
    field :reset_digest, :binary, redact: true
    field :reset_expires_at, :utc_datetime
  end
end
