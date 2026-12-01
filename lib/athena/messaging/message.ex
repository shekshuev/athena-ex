defmodule Athena.Messaging.Message do
  @moduledoc "A conversation message with text, attachments, or both."
  use Ecto.Schema
  import Ecto.Changeset
  alias Athena.Messaging.{Conversation, MessageAttachment, MessageMention}

  @type t :: %__MODULE__{}

  @max_length 4000

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "messages" do
    belongs_to :conversation, Conversation
    field :account_id, :binary_id
    field :kind, Ecto.Enum, values: [:text, :attachment], default: :text
    field :body, :string
    field :edited_at, :utc_datetime_usec
    field :deleted_at, :utc_datetime_usec

    has_many :mentions, MessageMention
    has_many :attachments, MessageAttachment, preload_order: [asc: :position]

    field :account, :any, virtual: true

    timestamps(type: :utc_datetime_usec)
  end

  @doc "The maximum allowed message length, in characters (matches Mattermost's default)."
  @spec max_length() :: pos_integer()
  def max_length, do: @max_length

  @doc """
  Builds a changeset for a new message.
  """
  @spec changeset(t(), map(), :text | :attachment) :: Ecto.Changeset.t()
  def changeset(message, attrs, kind \\ :text) do
    message
    |> cast(attrs, [:conversation_id, :account_id, :body], empty_values: [])
    |> put_change(:kind, kind)
    |> validate_required([:conversation_id, :account_id])
    |> validate_body(kind)
  end

  @doc "Builds a changeset for editing an existing message's text."
  @spec edit_changeset(t(), map()) :: Ecto.Changeset.t()
  def edit_changeset(message, attrs) do
    message
    |> cast(attrs, [:body], empty_values: [])
    |> validate_body(message.kind)
    |> put_change(:edited_at, DateTime.utc_now())
  end

  defp validate_body(changeset, kind) do
    changeset =
      changeset
      |> update_change(:body, &String.trim(&1 || ""))
      |> validate_length(:body, max: @max_length)

    if kind == :text, do: validate_required(changeset, [:body]), else: changeset
  end
end
