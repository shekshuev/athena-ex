defmodule Athena.Media do
  @moduledoc """
  Business logic for Media and S3 integrations.
  """

  alias Athena.Media.Delivery
  import Ecto.Query
  alias Athena.{Messaging, Repo, SystemSettings}
  alias Athena.Audit
  alias Athena.Media.{Chat, File, FileShare, Quota}
  alias Athena.Identity.{Acl, Account, Role}

  @kb 1024
  @mb 1024 * 1024
  @gb 1024 * 1024 * 1024

  defdelegate setup_storage!(), to: Athena.Media.Storage, as: :setup!
  defdelegate harden_storage!(opts \\ []), to: Athena.Media.Storage, as: :harden!
  defdelegate verify_storage!(bucket), to: Athena.Media.Storage, as: :verify!
  defdelegate audit_link_records(fetch), to: Athena.Media.Links, as: :scan

  defdelegate chat_attachment_count_limit(), to: Chat, as: :max_attachments
  defdelegate store_chat_upload(user, path, filename), to: Chat, as: :store_upload
  defdelegate list_attachable_files(user, params), to: Chat, as: :list_available
  defdelegate get_attachable_file(user, id), to: Chat, as: :get_available
  defdelegate attach_chat_files(user, ids), to: Chat, as: :attach
  defdelegate discard_chat_upload(owner_id, id), to: Chat, as: :discard
  defdelegate expire_chat_uploads(cutoff), to: Chat, as: :expire_uploads
  defdelegate expire_orphaned_chat_files(cutoff), to: Chat, as: :expire_orphans
  defdelegate retire_unused_chat_files(owner_id, ids), to: Chat, as: :retire_unused

  @doc "Reports records containing direct storage links, without changing data or exposing signed URLs."
  def audit_storage_links do
    %{
      content: Athena.Content.audit_storage_links(),
      submissions: Athena.Learning.audit_storage_links(),
      profiles: Athena.Identity.audit_storage_links()
    }
  end

  @doc """
  Retrieves a paginated list of files.
  """
  @spec list_files(map()) :: {:ok, {[File.t()], Flop.Meta.t()}} | {:error, Flop.Meta.t()}
  def list_files(params \\ %{}) do
    Flop.validate_and_run(File, params, for: File)
  end

  @doc """
  Retrieves a paginated list of files scoped by the given user's `files.read`
  permission and policies (e.g. `own_only`).
  """
  @spec list_files(map(), map(), keyword()) ::
          {:ok, {[File.t()], Flop.Meta.t()}} | {:error, Flop.Meta.t()}
  def list_files(user, params, _opts \\ []) do
    from(f in File)
    |> Acl.scope_query(user, "files.read")
    |> Flop.validate_and_run(params, for: File)
  end

  @doc """
  Retrieves a paginated list of a user's own personal files.
  """
  @spec list_personal_files(map(), map()) ::
          {:ok, {[File.t()], Flop.Meta.t()}} | {:error, Flop.Meta.t()}
  def list_personal_files(user, params \\ %{}) do
    File
    |> where([f], f.owner_id == ^user.id and f.context == :personal)
    |> Flop.validate_and_run(params, for: File)
  end

  @doc "Lists the viewer's files uploaded to or attached in chats."
  def list_chat_files(user, params) do
    attached_ids = Messaging.sent_attachment_file_ids(user)

    File
    |> where([f], f.owner_id == ^user.id)
    |> where(
      [f],
      f.context == :chat or (f.context == :personal and f.id in subquery(attached_ids))
    )
    |> Flop.validate_and_run(params, for: File)
  end

  @doc "Loads active file metadata for the owning context's attachments."
  def chat_files_by_id([]), do: %{}

  def chat_files_by_id(ids) do
    from(f in File, where: f.id in ^ids and f.context in [:personal, :chat])
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  @doc """
  Retrieves a paginated list of files other accounts have shared with the
  given user, plus every other account's public personal file – i.e. what
  a Google-Drive-style "Shared with me" tab shows. Never includes the
  user's own files, even if they share one of them with themselves.
  """
  @spec list_shared_with_me_files(map(), map()) ::
          {:ok, {[File.t()], Flop.Meta.t()}} | {:error, Flop.Meta.t()}
  def list_shared_with_me_files(user, params \\ %{}) do
    shared_file_ids =
      from(s in FileShare, where: s.account_id == ^user.id, select: s.media_file_id)

    File
    |> where([f], f.context == :personal and f.owner_id != ^user.id)
    |> where([f], f.is_public == true or f.id in subquery(shared_file_ids))
    |> Flop.validate_and_run(params, for: File)
  end

  @doc """
  Shares a personal file with another account. Only the file's owner may
  share it. Upserts so re-sharing with the same account is a no-op rather
  than a unique-constraint error.
  """
  @spec share_file(map(), File.t(), String.t()) ::
          {:ok, FileShare.t()}
          | {:error, Ecto.Changeset.t() | :forbidden | :cannot_share_with_owner}
  def share_file(user, %File{} = file, account_id) do
    cond do
      account_id == file.owner_id ->
        {:error, :cannot_share_with_owner}

      not owns_file?(user, file) ->
        {:error, :forbidden}

      true ->
        %FileShare{}
        |> FileShare.changeset(%{media_file_id: file.id, account_id: account_id})
        |> Repo.insert(
          on_conflict: [set: [updated_at: DateTime.utc_now(:second)]],
          conflict_target: [:media_file_id, :account_id]
        )
    end
  end

  @doc """
  Revokes a previously granted share. Only the file's owner may revoke it.
  """
  @spec revoke_file_share(map(), File.t(), String.t()) :: {:ok, :revoked} | {:error, :forbidden}
  def revoke_file_share(user, %File{} = file, account_id) do
    if owns_file?(user, file) do
      from(s in FileShare, where: s.media_file_id == ^file.id and s.account_id == ^account_id)
      |> Repo.delete_all()

      {:ok, :revoked}
    else
      {:error, :forbidden}
    end
  end

  @doc """
  Toggles whether a personal file is visible to every account (`is_public`).
  Only the file's owner may change it.
  """
  @spec toggle_file_public(map(), File.t(), boolean()) ::
          {:ok, File.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def toggle_file_public(user, %File{} = file, is_public) when is_boolean(is_public) do
    if owns_file?(user, file) do
      file |> Ecto.Changeset.change(%{is_public: is_public}) |> Repo.update()
    else
      {:error, :forbidden}
    end
  end

  @doc """
  Lists the accounts a file has been explicitly shared with.
  """
  @spec list_file_shares(File.t()) :: [%{account_id: String.t()}]
  def list_file_shares(%File{} = file) do
    Repo.all(
      from s in FileShare, where: s.media_file_id == ^file.id, select: %{account_id: s.account_id}
    )
  end

  @doc """
  Returns the subset of `file_ids` that have been explicitly shared with at
  least one other account – one query for a whole grid of files, so the
  "My files" list can show a "Shared" badge without an N+1.
  """
  @spec list_shared_file_ids([String.t()]) :: MapSet.t(String.t())
  def list_shared_file_ids([]), do: MapSet.new()

  def list_shared_file_ids(file_ids) do
    FileShare
    |> where([s], s.media_file_id in ^file_ids)
    |> select([s], s.media_file_id)
    |> distinct(true)
    |> Repo.all()
    |> MapSet.new()
  end

  defp owns_file?(user, %File{owner_id: owner_id, context: :personal}), do: user.id == owner_id
  defp owns_file?(_user, _file), do: false

  @doc """
  Formats a byte count as a human-readable string (e.g. "12.4 MB").
  """
  @spec format_bytes(integer()) :: String.t()
  def format_bytes(bytes) when is_integer(bytes) do
    cond do
      bytes >= @gb -> "#{Float.round(bytes / @gb, 1)} GB"
      bytes >= @mb -> "#{Float.round(bytes / @mb, 1)} MB"
      bytes >= @kb -> "#{Float.round(bytes / @kb, 1)} KB"
      true -> "#{bytes} B"
    end
  end

  @doc """
  Lists all roles with their storage quota limit and current usage,
  for the admin storage-quota management panel.
  """
  @spec list_role_quotas(map()) :: [%{role: Role.t(), used: integer(), limit: integer()}]
  def list_role_quotas(user) do
    if Acl.can?(user, "files.read") do
      default_quota_bytes = SystemSettings.default_file_quota_bytes()

      usage_subquery =
        from f in File,
          join: a in Account,
          on: a.id == f.owner_id,
          where: f.context in [:personal, :chat, :chat_pending, :chat_uploading],
          group_by: a.role_id,
          select: %{role_id: a.role_id, used: sum(f.size)}

      from(r in Role,
        left_join: u in subquery(usage_subquery),
        on: u.role_id == r.id,
        left_join: q in Quota,
        on: q.role_id == r.id,
        order_by: r.name,
        select: %{
          role: r,
          used: coalesce(u.used, 0),
          limit: coalesce(q.limit_bytes, ^default_quota_bytes)
        }
      )
      |> Repo.all()
      |> Enum.map(&Map.update!(&1, :used, fn used -> to_integer(used) end))
    else
      []
    end
  end

  defp to_integer(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_integer(int) when is_integer(int), do: int

  @doc """
  Sets or updates the storage quota for a role.
  """
  @spec set_quota(String.t(), integer()) :: {:ok, Quota.t()} | {:error, Ecto.Changeset.t()}
  def set_quota(role_id, limit_bytes) do
    %Quota{role_id: role_id}
    |> Quota.changeset(%{limit_bytes: limit_bytes})
    |> Repo.insert(
      on_conflict: {:replace, [:limit_bytes, :updated_at]},
      conflict_target: :role_id
    )
    |> Audit.on_ok("media.quota_set", &[role_id: &1.role_id, limit_bytes: &1.limit_bytes])
  end

  @doc """
  Deletes the quota setting for a role (fallback to default).
  """
  @spec delete_quota(String.t()) :: {integer(), nil | [term()]}
  def delete_quota(role_id) do
    Repo.delete_all(where(Quota, role_id: ^role_id))
  end

  @doc """
  Gets the current storage usage and limit for a user's personal files.
  """
  @spec get_usage(String.t(), String.t()) :: %{used: integer(), limit: integer()}
  def get_usage(owner_id, role_id) do
    limit =
      case Repo.get(Quota, role_id) do
        nil -> SystemSettings.default_file_quota_bytes()
        %Quota{limit_bytes: bytes} -> bytes
      end

    used =
      File
      |> where(
        [f],
        f.owner_id == ^owner_id and
          f.context in [:personal, :chat, :chat_pending, :chat_uploading]
      )
      |> select([f], sum(f.size))
      |> Repo.one()
      |> case do
        nil -> 0
        %Decimal{} = d -> Decimal.to_integer(d)
        int when is_integer(int) -> int
      end

    %{used: used, limit: limit}
  end

  @doc """
  Checks if the user has enough space to upload a personal file.
  Returns `:ok` or `{:error, :quota_exceeded}`.
  """
  @spec check_quota(String.t(), String.t(), integer()) :: :ok | {:error, :quota_exceeded}
  def check_quota(owner_id, role_id, file_size) do
    %{used: used, limit: limit} = get_usage(owner_id, role_id)

    if used + file_size <= limit do
      :ok
    else
      {:error, :quota_exceeded}
    end
  end

  @doc """
  Generates a presigned URL for direct upload to MinIO.
  """
  @spec generate_upload_url(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def generate_upload_url(bucket, key) do
    public_config = get_public_config()

    if Delivery.allowed_upload?(key) do
      ExAws.S3.presigned_url(public_config, :put, bucket, key,
        expires_in: 900,
        headers: [{"content-type", upload_content_type(key)}]
      )
    else
      {:error, :unsupported_file_type}
    end
  end

  defdelegate upload_content_type(key), to: Delivery, as: :content_type

  @doc "Creates an owner-scoped upload slot for a course participant's answer."
  def prepare_submission_upload(user, course_id, filename) do
    if Athena.Learning.can_upload_submission_media?(user, course_id) do
      bucket = Application.get_env(:athena, __MODULE__)[:bucket] || "athena"
      clean_name = String.replace(filename, ~r/[^a-zA-Z0-9_\-.]/, "_")
      key = "submissions/#{user.id}/#{course_id}/#{Ecto.UUID.generate()}-#{clean_name}"

      with {:ok, url} <- generate_upload_url(bucket, key) do
        {:ok,
         %{
           uploader: "S3",
           url: url,
           key: key,
           bucket: bucket,
           content_type: upload_content_type(key),
           url_for_saved_entry: "/media/#{key}"
         }}
      end
    else
      {:error, :forbidden}
    end
  end

  @doc """
  Generates a presigned URL for downloading a file directly from MinIO.
  """
  @spec generate_download_url(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def generate_download_url(bucket, key) do
    public_config = get_public_config()

    ExAws.S3.presigned_url(public_config, :get, bucket, key,
      expires_in: 900,
      query_params: Delivery.download_params(key)
    )
  end

  @doc "Checks file authorization before issuing a download signature."
  def download_url(user, key) do
    bucket = Application.get_env(:athena, __MODULE__)[:bucket] || "athena"

    if Athena.Media.Access.allowed?(user, key) do
      generate_download_url(bucket, key)
    else
      {:error, :forbidden}
    end
  end

  @doc "Escaped LIKE prefilter for JSON media references; callers must still check exact references."
  def reference_search_pattern(key) do
    escaped = String.replace("/media/" <> key, ["!", "%", "_"], &("!" <> &1))
    "%" <> escaped <> "%"
  end

  @doc "Checks an exact /media URL reference within JSON content."
  def references_key?(value, key) when is_binary(value), do: value == "/media/" <> key

  def references_key?(value, key) when is_map(value),
    do: Enum.any?(value, fn {_field, item} -> references_key?(item, key) end)

  def references_key?(value, key) when is_list(value),
    do: Enum.any?(value, &references_key?(&1, key))

  def references_key?(_value, _key), do: false

  @doc false
  defp get_public_config do
    config = ExAws.Config.new(:s3)
    media_conf = Application.get_env(:athena, Athena.Media)

    host = media_conf[:public_host] || config.host

    port =
      case media_conf[:public_port] do
        nil -> config.port
        p when is_binary(p) -> String.to_integer(p)
        p -> p
      end

    scheme = media_conf[:public_scheme] || config.scheme

    %{config | host: host, port: port, scheme: scheme}
  end

  @doc """
  Retrieves a single file by id.
  """
  @spec get_file(String.t()) :: File.t() | nil
  def get_file(id), do: Repo.get(File, id)

  @doc """
  Retrieves a single file by its S3 key.
  """
  @spec get_file_by_key(String.t()) :: File.t() | nil
  def get_file_by_key(key), do: Repo.get_by(File, key: key)

  @doc """
  Whether `account_id` may download a `:personal` file: its owner, anyone
  it's been explicitly shared with, or anyone at all if it's public.

  Scoped to `context: :personal` on purpose - other media contexts
  (avatars, course materials, submissions) have their own, separate access
  expectations and are unaffected by personal-file sharing.
  """
  @spec can_download_personal_file?(String.t(), File.t()) :: boolean()
  def can_download_personal_file?(account_id, %File{context: :personal} = file) do
    file.owner_id == account_id or file.is_public or
      Repo.exists?(
        from s in FileShare, where: s.media_file_id == ^file.id and s.account_id == ^account_id
      )
  end

  @doc """
  Prepares a presigned S3 upload for a user's own avatar.

  Unlike course material uploads, this is not scoped by course/section
  ownership – any authenticated account may upload its own avatar.
  """
  @spec prepare_avatar_upload(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def prepare_avatar_upload(account_id, filename) do
    bucket = Application.get_env(:athena, Athena.Media)[:bucket] || "athena"

    unique_filename = "#{Ecto.UUID.generate()}-#{filename}"
    key = "avatars/#{account_id}/#{unique_filename}"

    case generate_upload_url(bucket, key) do
      {:ok, presigned_url} ->
        meta = %{
          uploader: "S3",
          content_type: upload_content_type(key),
          url: presigned_url,
          url_for_saved_entry: "/media/#{key}",
          bucket: bucket,
          key: key
        }

        {:ok, meta}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Prepares a presigned S3 upload for a user's own personal file.

  Any authenticated account may upload to its own personal storage space;
  the actual quota check happens separately once the file size is known
  (see `check_quota/3`).
  """
  @spec prepare_personal_upload(map(), String.t()) :: {:ok, map()} | {:error, term()}
  def prepare_personal_upload(user, filename) do
    bucket = Application.get_env(:athena, Athena.Media)[:bucket] || "athena"

    unique_filename = "#{Ecto.UUID.generate()}-#{filename}"
    key = "personal/#{user.id}/#{unique_filename}"

    case generate_upload_url(bucket, key) do
      {:ok, presigned_url} ->
        meta = %{
          uploader: "S3",
          content_type: upload_content_type(key),
          url: presigned_url,
          url_for_saved_entry: "/media/#{key}",
          bucket: bucket,
          key: key
        }

        {:ok, meta}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Records a successful personal upload against the same quota as chat attachments."
  def create_personal_file(user, attrs) do
    attrs = Map.merge(attrs, %{"owner_id" => user.id, "context" => "personal"})

    case create_quota_file(user, attrs) do
      {:error, :quota_exceeded} = error ->
        bucket = Map.fetch!(attrs, "bucket")
        key = Map.fetch!(attrs, "key")

        if is_nil(Repo.get_by(File, bucket: bucket, key: key)) do
          ExAws.S3.delete_object(bucket, key) |> ExAws.request()
        end

        error

      result ->
        result
    end
  end

  @doc false
  def create_quota_file(user, attrs) do
    size = Map.get(attrs, :size) || Map.fetch!(attrs, "size")

    Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "media-quota:" <> user.id
      ])

      with :ok <- check_quota(user.id, user.role_id, size),
           {:ok, file} <- create_file(attrs) do
        file
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Persists file metadata into the database after a successful S3 upload.
  """
  @spec create_file(map()) :: {:ok, File.t()} | {:error, Ecto.Changeset.t()}
  def create_file(attrs) do
    %File{}
    |> File.changeset(attrs)
    |> Repo.insert()
    |> Audit.on_ok(
      "media.file_uploaded",
      &[file_id: &1.id, context: &1.context, size: &1.size, owner_id: &1.owner_id]
    )
  end

  @doc "Deletes file metadata and removes the backing object."
  @spec delete_file(File.t()) :: {:ok, File.t()} | {:error, term()}
  def delete_file(%File{context: :chat} = file), do: delete_file_in_background(file)

  def delete_file(%File{context: :personal} = file) do
    if Messaging.file_attached?(file.id) do
      delete_file_in_background(file)
    else
      delete_file_immediately(file)
    end
  end

  def delete_file(%File{} = file), do: delete_file_immediately(file)

  defp delete_file_in_background(file) do
    case Repo.transaction(fn -> delete_locked_file(file.id) end) do
      {:ok, nil} ->
        {:ok, file}

      {:ok, deleted} ->
        notify_chat_files_changed(deleted.owner_id)
        {:ok, announce_file_deleted(deleted)}

      error ->
        error
    end
  end

  defp delete_locked_file(id) do
    case Repo.one(from(f in File, where: f.id == ^id, lock: "FOR UPDATE")) do
      nil ->
        nil

      current ->
        case queue_object_deletion(current) do
          {:ok, deleted} -> deleted
          {:error, reason} -> Repo.rollback(reason)
        end
    end
  end

  @doc false
  # The caller holds the row lock and owns the transaction.
  def queue_object_deletion(%File{} = file) do
    job = Athena.Workers.DeleteMediaObject.new(%{bucket: file.bucket, key: file.key})

    with {:ok, deleted} <- Repo.delete(file),
         {:ok, _job} <- Oban.insert(job) do
      {:ok, deleted}
    end
  end

  defp delete_file_immediately(file) do
    case ExAws.S3.delete_object(file.bucket, file.key) |> ExAws.request() do
      {:ok, _} ->
        case Repo.delete(file) do
          {:ok, deleted} -> {:ok, announce_file_deleted(deleted)}
          error -> error
        end

      error ->
        Audit.error("media.file_delete_failed", file_id: file.id, reason: inspect(error))
        error
    end
  end

  @doc false
  def announce_file_deleted(file) do
    Audit.event("media.file_deleted",
      file_id: file.id,
      context: file.context,
      owner_id: file.owner_id
    )

    if file.context in [:personal, :chat], do: Messaging.notify_attachment_deleted(file.id)

    file
  end

  @doc false
  def notify_chat_files_changed(owner_id) do
    Phoenix.PubSub.broadcast(Athena.PubSub, "files:#{owner_id}", {:chat_files_changed, owner_id})
  end

  @doc """
  Finds a file by its S3 key and deletes it from both S3 and the database.
  """
  @spec delete_file_by_key(String.t()) :: {:ok, File.t() | nil} | {:error, term()}
  def delete_file_by_key(key) do
    case get_file_by_key(key) do
      %File{} = file -> delete_file(file)
      nil -> {:ok, nil}
    end
  end
end
