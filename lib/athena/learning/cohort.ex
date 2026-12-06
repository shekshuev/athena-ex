defmodule Athena.Learning.Cohort do
  @moduledoc """
  Represents a student cohort or academic group.
  Cohorts are independent of courses and can be enrolled in multiple courses over time.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias Athena.Learning.{CohortMembership, Instructor, CohortInstructor}

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @derive {
    Flop.Schema,
    filterable: [:name, :description, :type],
    sortable: [:name, :inserted_at],
    default_limit: 10,
    default_order: %{
      order_by: [:inserted_at],
      order_directions: [:desc]
    }
  }

  schema "cohorts" do
    field :name, :string
    field :description, :string
    field :type, Ecto.Enum, values: [:academic, :team], default: :academic
    field :instructor_ids, {:array, :binary_id}, virtual: true
    field :owner_id, :binary_id

    field :chat_mode, Ecto.Enum,
      values: [:participants, :instructors, :read_only],
      default: :participants

    field :nudges_enabled, :boolean, default: false

    has_many :memberships, CohortMembership

    many_to_many :instructors, Instructor,
      join_through: CohortInstructor,
      on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(cohort, attrs) do
    cohort
    |> cast(attrs, [:name, :description, :instructor_ids, :type, :nudges_enabled])
    |> validate_required([:name, :type, :owner_id])
  end

  @doc "Validates changes to the group's chat settings."
  def chat_settings_changeset(cohort, attrs) do
    cohort
    |> cast(attrs, [:chat_mode])
    |> validate_required([:chat_mode])
  end
end
