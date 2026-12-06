defmodule Athena.Identity.AdminRecoveryCode do
  @moduledoc false

  use Ecto.Schema

  @primary_key false
  schema "admin_recovery_codes" do
    field :account_id, :binary_id, primary_key: true
    field :request_id, :binary_id
    field :requested_by_id, :binary_id
    field :approved_by_id, :binary_id
    field :code_digest, :binary, redact: true
    field :code_expires_at, :utc_datetime
    field :reset_digest, :binary, redact: true
    field :reset_expires_at, :utc_datetime
  end
end
