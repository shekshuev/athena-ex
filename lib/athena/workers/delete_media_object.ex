defmodule Athena.Workers.DeleteMediaObject do
  @moduledoc "Removes the storage object after its metadata has been deleted."

  use Oban.Worker, queue: :maintenance, max_attempts: 10

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"bucket" => bucket, "key" => key}}) do
    case ExAws.S3.delete_object(bucket, key) |> ExAws.request() do
      {:ok, _} -> :ok
      {:error, {:http_error, 404, _}} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
