defmodule Athena.Learning.Workers.FinalizeExam do
  @moduledoc "Submits a timed exam when its persisted deadline has passed."
  use Oban.Worker, queue: :default, max_attempts: 10

  alias Athena.Learning

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"submission_id" => submission_id}}) do
    case Learning.expire_exam(submission_id) do
      {:ok, _outcome} ->
        :ok

      {:error, {:before_deadline, expires_at}} ->
        {:snooze, max(1, DateTime.diff(expires_at, DateTime.utc_now(), :second) + 1)}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
