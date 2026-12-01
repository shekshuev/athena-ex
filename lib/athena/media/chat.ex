defmodule Athena.Media.Chat do
  @moduledoc false

  import Ecto.Query

  alias Athena.{Media, Messaging, Repo, SystemSettings}
  alias Athena.Media.{Delivery, File}

  @max_attachments 5

  def max_attachments, do: @max_attachments

  def store_upload(user, path, filename) do
    name = filename |> String.replace("\\", "/") |> Path.basename()
    key = "chat/#{Ecto.UUID.generate()}/#{name}"
    bucket = Application.get_env(:athena, Media)[:bucket] || "athena"

    with true <- valid_name?(name) and Delivery.allowed_upload?(key),
         {:ok, %{size: size}} <- Elixir.File.stat(path),
         true <- size > 0 and size <= SystemSettings.chat_attachment_limit_bytes(),
         {:ok, file} <-
           Media.create_quota_file(user, %{
             bucket: bucket,
             key: key,
             original_name: name,
             mime_type: MIME.from_path(name),
             size: size,
             owner_id: user.id,
             context: :chat_uploading
           }) do
      upload(file, path)
    else
      false -> {:error, :invalid_attachment}
      {:error, _} = error -> error
    end
  end

  defp valid_name?(name) do
    byte_size(name) in 1..213 and not String.contains?(name, ["\0", "\r", "\n"])
  end

  defp upload(file, path) do
    result =
      with {:ok, body} <- Elixir.File.read(path) do
        ExAws.S3.put_object(file.bucket, file.key, body,
          content_type: Delivery.content_type(file.key)
        )
        |> ExAws.request()
      end

    case result do
      {:ok, _} ->
        file
        |> Ecto.Changeset.change(context: :chat_pending)
        |> Repo.update()

      {:error, _} ->
        discard(file.owner_id, file.id)
        {:error, :upload_failed}
    end
  end

  def list_available(user, params) do
    from(f in File,
      where:
        f.owner_id == ^user.id and f.context in [:personal, :chat] and
          f.size <= ^SystemSettings.chat_attachment_limit_bytes()
    )
    |> Flop.validate_and_run(params, for: File)
  end

  def get_available(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, file_id} ->
        Repo.one(
          from(f in File,
            where:
              f.id == ^file_id and f.owner_id == ^user.id and f.context in [:personal, :chat] and
                f.size <= ^SystemSettings.chat_attachment_limit_bytes()
          )
        )

      :error ->
        nil
    end
  end

  # Called inside the transaction that creates the referencing message.
  def attach(_user, []), do: {:ok, []}

  def attach(user, ids) when is_list(ids) and length(ids) <= @max_attachments do
    case Ecto.Type.cast({:array, Ecto.UUID}, ids) do
      {:ok, ids} -> attach_owned_files(user, ids)
      :error -> {:error, :invalid_attachment}
    end
  end

  def attach(_user, _ids), do: {:error, :invalid_attachment}

  defp attach_owned_files(user, ids) do
    files =
      from(f in File,
        where: f.id in ^ids and f.owner_id == ^user.id,
        where: f.context in [:personal, :chat, :chat_pending],
        where: f.size <= ^SystemSettings.chat_attachment_limit_bytes(),
        order_by: f.id,
        lock: "FOR UPDATE"
      )
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    if map_size(files) == length(ids) do
      Enum.map(ids, &Map.fetch!(files, &1))
      |> promote_pending()
    else
      {:error, :invalid_attachment}
    end
  end

  defp promote_pending(files) do
    pending_ids = for %{context: :chat_pending, id: id} <- files, do: id

    from(f in File, where: f.id in ^pending_ids)
    |> Repo.update_all(set: [context: :chat, updated_at: DateTime.utc_now(:second)])

    {:ok, files}
  end

  def discard(owner_id, id) do
    Repo.transaction(fn ->
      query =
        from(f in File,
          where:
            f.id == ^id and f.owner_id == ^owner_id and
              f.context in [:chat_pending, :chat_uploading],
          lock: "FOR UPDATE"
        )

      case Repo.one(query) do
        nil -> :ok
        file -> delete_pending(file)
      end
    end)
  end

  def expire_uploads(cutoff) do
    from(f in File,
      where: f.context in [:chat_pending, :chat_uploading] and f.inserted_at < ^cutoff,
      select: {f.owner_id, f.id}
    )
    |> Repo.all()
    |> Enum.each(fn {owner_id, id} -> discard(owner_id, id) end)
  end

  # Serialize removal with both message deletion and reattachment of the same file.
  # Only files originally uploaded to chat have no independent library use.
  def retire_unused(_owner_id, []), do: {:ok, []}

  def retire_unused(owner_id, ids) do
    live_ids = Messaging.live_attachment_file_ids()

    from(f in File,
      where: f.id in ^ids and f.owner_id == ^owner_id and f.context == :chat,
      order_by: f.id,
      lock: "FOR UPDATE"
    )
    |> Repo.all()
    |> Enum.reduce_while({:ok, []}, fn file, {:ok, deleted} ->
      if Repo.exists?(where(live_ids, [a], a.file_id == ^file.id)) do
        {:cont, {:ok, deleted}}
      else
        queue_retirement(file, deleted)
      end
    end)
  end

  defp queue_retirement(file, deleted) do
    case Media.queue_object_deletion(file) do
      {:ok, file} -> {:cont, {:ok, [file | deleted]}}
      {:error, _} = error -> {:halt, error}
    end
  end

  def expire_orphans(cutoff) do
    live_ids = Messaging.live_attachment_file_ids()

    from(f in File,
      where: f.context == :chat and f.inserted_at < ^cutoff and f.id not in subquery(live_ids),
      select: {f.owner_id, f.id}
    )
    |> Repo.all()
    |> Enum.reduce_while(:ok, fn {owner_id, id}, :ok ->
      case expire_orphan(owner_id, id) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp expire_orphan(owner_id, id) do
    result =
      Repo.transaction(fn ->
        case retire_unused(owner_id, [id]) do
          {:ok, files} -> files
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, []} ->
        :ok

      {:ok, [file]} ->
        Media.announce_file_deleted(file)
        Media.notify_chat_files_changed(owner_id)

      {:error, _} = error ->
        error
    end
  end

  defp delete_pending(file) do
    case Media.delete_file(file) do
      {:ok, _} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end
end
