defmodule Athena.Content.Blocks do
  @moduledoc """
  Internal business logic for managing Content Blocks.

  Implements double precision indexing (gap of 1024) to allow easy
  drag-and-drop reordering without recalculating the entire table.
  """

  import Ecto.Query
  alias Athena.{Repo, Media, Identity}
  alias Athena.Audit
  alias Athena.Content.{Block, Course, Section, Policy, SearchIndex}
  alias Athena.Identity.Account

  @doc """
  Retrieves all blocks for a specific section, ordered by their `order` index.
  If a user is provided, filters the blocks based on access policies.
  """
  @spec list_blocks_by_section(String.t(), Account.t() | nil | :all) :: [
          Block.t()
        ]
  def list_blocks_by_section(section_id, user_or_mode \\ :all) do
    blocks =
      Block
      |> where([b], b.section_id == ^section_id)
      |> order_by([b], asc: b.order)
      |> Repo.all()

    if user_or_mode == :all or blocks == [] do
      blocks
    else
      sections = %{section_id => Repo.get(Section, section_id)}
      Enum.filter(blocks, &Policy.can_view?(user_or_mode, &1, [], sections: sections))
    end
  end

  @doc """
  Where a survey is actually used: every `:survey` block pointing at it, with
  the course and section it sits in.

  A survey reaches students through a block in a course and nowhere else, so
  this is what tells an author whether anybody can answer the thing they just
  published - and, positively, which courses they would be changing if they
  edited it.
  """
  @spec courses_using_survey(binary()) :: [map()]
  def courses_using_survey(survey_id) when is_binary(survey_id) do
    from(b in Block,
      join: s in Section,
      on: s.id == b.section_id,
      join: c in Course,
      on: c.id == s.course_id,
      where: b.type == :survey and fragment("? ->> 'survey_id'", b.content) == ^survey_id,
      where: is_nil(c.deleted_at),
      order_by: [asc: c.title, asc: s.order],
      select: %{
        block_id: b.id,
        section_id: s.id,
        section_title: s.title,
        course_id: c.id,
        course_title: c.title,
        course_status: c.status
      }
    )
    |> Repo.all()
  end

  @doc """
  How many `:survey` blocks point at each of `survey_ids`, as
  `%{survey_id => count}`.

  Batched because the survey list shows this per row, and one query per row
  would be N+1 on a screen whose whole job is to list surveys.
  """
  @spec survey_usage_counts([binary()]) :: %{binary() => non_neg_integer()}
  def survey_usage_counts([]), do: %{}

  def survey_usage_counts(survey_ids) do
    from(b in Block,
      where: b.type == :survey,
      where: fragment("? ->> 'survey_id'", b.content) in ^survey_ids,
      group_by: fragment("? ->> 'survey_id'", b.content),
      select: {fragment("? ->> 'survey_id'", b.content), count(b.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Retrieves all blocks for multiple sections.
  Used for bulk operations like calculating course-wide unlock schedules.
  """
  @spec list_blocks_by_section_ids([String.t()]) :: [Block.t()]
  def list_blocks_by_section_ids(section_ids) do
    Block
    |> where([b], b.section_id in ^section_ids)
    |> Repo.all()
  end

  @doc """
  Like `list_blocks_by_section_ids/1`, but without the `content` and derived
  `search_text` columns, which are left at their schema defaults.

  A block's `content` holds the whole tiptap document (question text, options,
  embedded media) and is by far the heaviest column. Callers that only look at
  ids, types, ordering, visibility, or the access/completion/engagement rules
  (progress, unlock schedule, gates, engagement metrics) must use this instead
  of dragging every block's content out of the database on every call.
  """
  @spec list_block_headers_by_section_ids([String.t()]) :: [Block.t()]
  def list_block_headers_by_section_ids(section_ids) do
    Block
    |> where([b], b.section_id in ^section_ids)
    |> select([b], struct(b, ^header_fields()))
    |> Repo.all()
  end

  defp header_fields, do: Block.__schema__(:fields) -- [:content, :search_text]

  @doc """
  Retrieves a single block by its ID without ACL (internal/student use).
  """
  @spec get_block(String.t()) :: {:ok, Block.t()} | {:error, :not_found}
  def get_block(id) do
    case Repo.get(Block, id) do
      nil -> {:error, :not_found}
      block -> {:ok, block}
    end
  end

  @doc "Checks a multicode submission language without loading unrelated block content."
  def code_submission_language_available?(id, language) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      language = if is_binary(language), do: language, else: ""

      case Repo.one(
             from b in Block,
               where: b.id == ^id and b.type == :multicode,
               select:
                 fragment(
                   "? - ARRAY['body', 'render_prompt_as_image']",
                   b.content
                 )
           ) do
        nil -> true
        content -> Athena.Content.Multicode.available?(content, language)
      end
    else
      :error -> true
    end
  end

  @doc """
  Like `get_block/1`, but without the heavy `content` and `search_text`
  columns - for callers that only need the block's type,
  section, ordering or rules.
  """
  @spec get_block_header(String.t()) :: {:ok, Block.t()} | {:error, :not_found}
  def get_block_header(id) do
    Block
    |> where([b], b.id == ^id)
    |> select([b], struct(b, ^header_fields()))
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      block -> {:ok, block}
    end
  end

  @doc """
  Retrieves a single block by its ID, scoped by user ACL permissions on the parent course.
  """
  @spec get_block(map(), String.t()) :: {:ok, Block.t()} | {:error, :not_found}
  def get_block(user, id) do
    block = Repo.get(Block, id)

    if block do
      if can_edit_section?(user, block.section_id) do
        {:ok, block}
      else
        {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  @doc """
  Creates a new block.

  If `order` is provided, it uses it directly.
  If `after_id` is provided, it calculates the order to place the new block immediately after it.
  If neither is provided, it automatically calculates the next order
  by finding the maximum order in the section and adding 1024.
  """
  @spec create_block(map(), map()) ::
          {:ok, Block.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def create_block(user, attrs) do
    section_id = Map.get(attrs, "section_id") || Map.get(attrs, :section_id)

    if section_id && can_edit_section?(user, section_id) do
      order = Map.get(attrs, "order")
      after_id = Map.get(attrs, "after_id")

      final_order =
        cond do
          not is_nil(order) ->
            order

          not is_nil(after_id) ->
            calculate_order_after(section_id, after_id)

          true ->
            calculate_next_order(section_id)
        end

      merged_attrs =
        attrs
        |> Map.put("order", final_order)
        |> Map.delete("after_id")
        |> Map.delete(:after_id)

      %Block{}
      |> Block.changeset(merged_attrs)
      |> SearchIndex.insert()
      |> Audit.on_ok(
        "block.created",
        &[block_id: &1.id, section_id: &1.section_id, type: &1.type, by: user.id]
      )
    else
      Audit.warning("block.create_refused", section_id: section_id, by: user.id)
      {:error, :forbidden}
    end
  end

  @doc """
  Duplicates a block, inserting the copy immediately after the original in
  the same section. Carries over content, visibility, and the three policy
  embeds (access_rules/completion_rule/engagement_rule) as-is; per-student
  data (progress, submissions, engagement stats) is keyed by block id and
  is never attached to a `Block` association, so a plain field copy can't
  drag any of it along.
  """
  @spec duplicate_block(map(), Block.t()) ::
          {:ok, Block.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def duplicate_block(user, %Block{} = block) do
    attrs = %{
      "type" => block.type,
      "content" => block.content,
      "visibility" => block.visibility,
      "interaction_mode" => block.interaction_mode,
      "access_rules" => embed_to_map(block.access_rules),
      "completion_rule" => embed_to_map(block.completion_rule),
      "engagement_rule" => embed_to_map(block.engagement_rule),
      "section_id" => block.section_id,
      "after_id" => block.id
    }

    attrs
    |> then(&create_block(user, &1))
    |> Audit.on_ok(
      "block.duplicated",
      &[block_id: &1.id, source_block_id: block.id, section_id: &1.section_id, by: user.id]
    )
  end

  @doc false
  defp embed_to_map(nil), do: nil
  defp embed_to_map(%_{} = embed), do: Map.from_struct(embed)

  @doc """
  Updates an existing block's content or type.
  """
  @spec update_block(map(), Block.t(), map()) ::
          {:ok, Block.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def update_block(user, %Block{} = block, attrs) do
    new_section_id = Map.get(attrs, "section_id") || Map.get(attrs, :section_id, block.section_id)

    has_rights? =
      can_edit_section?(user, block.section_id) and
        (new_section_id == block.section_id or can_edit_section?(user, new_section_id))

    if has_rights? do
      block
      |> Block.changeset(attrs)
      |> SearchIndex.update()
      |> Audit.on_ok(
        "block.updated",
        &[block_id: &1.id, section_id: &1.section_id, type: &1.type, by: user.id]
      )
    else
      Audit.warning("block.update_refused", block_id: block.id, by: user.id)
      {:error, :forbidden}
    end
  end

  @doc """
  Moves a block to a different section, appending it to the end.

  The block-level equivalent of `Sections.update_section/3`'s parent_id
  change: blocks don't nest, so there's no ltree path to recompute, just a
  fresh `order` at the end of the destination section (via
  `calculate_next_order/1`, the same gap-of-1024 scheme `create_block/2`
  uses). Forbids moving across courses, mirroring
  `Sections.validate_parent_course/2` - the Builder's "Move to" modal only
  ever offers same-course sections as targets, but this shouldn't rely on
  the caller alone to guarantee that.
  """
  @spec move_block(map(), Block.t(), String.t()) ::
          {:ok, Block.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def move_block(user, %Block{} = block, new_section_id) do
    with true <- can_edit_section?(user, block.section_id),
         true <- can_edit_section?(user, new_section_id),
         true <- same_course?(block.section_id, new_section_id) do
      block
      |> Ecto.Changeset.change(%{
        section_id: new_section_id,
        order: calculate_next_order(new_section_id)
      })
      |> Repo.update()
      |> Audit.on_ok(
        "block.moved",
        &[
          block_id: &1.id,
          from_section_id: block.section_id,
          to_section_id: &1.section_id,
          by: user.id
        ]
      )
    else
      _ ->
        Audit.warning("block.move_refused",
          block_id: block.id,
          to_section_id: new_section_id,
          by: user.id
        )

        {:error, :forbidden}
    end
  end

  defp same_course?(section_id, section_id), do: true

  defp same_course?(section_id_a, section_id_b) do
    Repo.get(Section, section_id_a).course_id == Repo.get(Section, section_id_b).course_id
  end

  @doc """
  Reorders a block by moving it to a new index within its section.
  Calculates the gap-based order automatically.
  """
  @spec reorder_block(map(), Block.t(), integer()) ::
          {:ok, Block.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def reorder_block(user, %Block{} = block, new_index) do
    if can_edit_section?(user, block.section_id) do
      blocks =
        Block
        |> where([b], b.section_id == ^block.section_id and b.id != ^block.id)
        |> order_by([b], asc: b.order)
        |> Repo.all()

      reordered = List.insert_at(blocks, new_index, block)

      prev = if new_index > 0, do: Enum.at(reordered, new_index - 1), else: nil
      next = Enum.at(reordered, new_index + 1)

      new_order = calculate_new_order(prev, next)

      block
      |> Ecto.Changeset.change(%{order: new_order})
      |> Repo.update()
      |> Audit.on_ok(
        "block.reordered",
        &[block_id: &1.id, section_id: &1.section_id, index: new_index, by: user.id]
      )
    else
      Audit.warning("block.reorder_refused", block_id: block.id, by: user.id)
      {:error, :forbidden}
    end
  end

  @doc false
  defp calculate_new_order(nil, nil), do: 1024
  defp calculate_new_order(nil, next), do: div(next.order, 2)
  defp calculate_new_order(prev, nil), do: prev.order + 1024
  defp calculate_new_order(prev, next), do: div(prev.order + next.order, 2)

  @doc """
  Permanently deletes a block.
  Media cleanup is handled asynchronously by Oban (Athena.Workers.MediaCleanup).
  """
  @spec delete_block(map(), Block.t()) ::
          {:ok, Block.t()} | {:error, Ecto.Changeset.t() | :forbidden}
  def delete_block(user, %Block{} = block) do
    if can_edit_section?(user, block.section_id) do
      block
      |> Repo.delete()
      |> Audit.on_ok(
        "block.deleted",
        &[block_id: &1.id, section_id: &1.section_id, type: &1.type, by: user.id]
      )
    else
      Audit.warning("block.delete_refused", block_id: block.id, by: user.id)
      {:error, :forbidden}
    end
  end

  @doc """
  Prepares data for direct upload to S3.
  Ensures user has appropriate rights depending on the upload context.
  """
  def prepare_media_upload(user, course_id, filename, upload_context \\ "course_material") do
    cond do
      upload_context == "submission" ->
        Media.prepare_submission_upload(user, course_id, filename)

      can_edit_course?(user, course_id) ->
        bucket = Application.get_env(:athena, Athena.Media)[:bucket] || "athena"
        prefix = if course_id == "library", do: "library/#{user.id}", else: "courses/#{course_id}"
        clean_name = String.replace(filename, ~r/[^a-zA-Z0-9_\-.]/, "_")
        key = "#{prefix}/#{Ecto.UUID.generate()}-#{clean_name}"

        with {:ok, url} <- Media.generate_upload_url(bucket, key) do
          {:ok,
           %{
             uploader: "S3",
             url: url,
             bucket: bucket,
             key: key,
             content_type: Media.upload_content_type(key),
             url_for_saved_entry: "/media/#{key}"
           }}
        end

      true ->
        {:error, :forbidden}
    end
  end

  @doc """
  Creates a file entry in Media and attaches its URL to the block's content.
  Executed in a single database transaction.
  """
  def attach_media_to_block(user, %Block{} = block, meta, file_info) do
    if can_edit_section?(user, block.section_id) do
      file_attrs = %{
        "bucket" => meta.bucket,
        "key" => meta.key,
        "original_name" => file_info.name,
        "mime_type" => file_info.type,
        "size" => file_info.size,
        "context" => "course_material",
        "owner_id" => user.id
      }

      new_content = Map.put(block.content || %{}, "url", meta.url_for_saved_entry)

      Ecto.Multi.new()
      |> Ecto.Multi.run(:file, fn _repo, _changes ->
        Media.create_file(file_attrs)
      end)
      |> Ecto.Multi.run(:block, fn _repo, _changes ->
        block
        |> Block.changeset(%{"content" => new_content})
        |> SearchIndex.update()
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{block: updated_block}} ->
          {:ok, updated_block}

        {:error, _failed_operation, failed_value, _changes_so_far} ->
          {:error, failed_value}
      end
    else
      {:error, :forbidden}
    end
  end

  @doc """
  Returns a map of block headers (blocks without `content`, see
  `get_block_header/1`) by their IDs.
  """
  @spec get_blocks_map([String.t()]) :: %{String.t() => Block.t()}
  def get_blocks_map(ids) do
    Block
    |> where([b], b.id in ^ids)
    |> select([b], struct(b, ^header_fields()))
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  @doc """
  Returns a map of %{section_id => blocks_count} for all sections in a course.
  """
  def count_blocks_by_course(course_id) do
    Block
    |> join(:inner, [b], s in Section, on: b.section_id == s.id)
    |> where([b, s], s.course_id == ^course_id)
    |> group_by([b], b.section_id)
    |> select([b], {b.section_id, count(b.id)})
    |> Repo.all()
    |> Map.new()
  end

  defp can_edit_course?(user, "library"),
    do: Identity.can?(user, "library.create") or Identity.can?(user, "library.update")

  defp can_edit_course?(user, course_id) do
    case Repo.get(Course, course_id) do
      %Course{deleted_at: nil} = course -> Athena.Content.Courses.can_edit_course?(user, course)
      _ -> false
    end
  end

  defp can_edit_section?(user, section_id) do
    section = Repo.get(Section, section_id)

    if section do
      course_id = section.course_id

      acl_check =
        Course
        |> where([c], c.id == ^course_id and is_nil(c.deleted_at))
        |> Identity.scope_query(user, "courses.update")
        |> Repo.exists?()

      if acl_check do
        true
      else
        Repo.exists?(
          from cs in Athena.Content.CourseShare,
            where:
              cs.course_id == ^course_id and
                cs.account_id == ^user.id and
                cs.role == :writer
        )
      end
    else
      false
    end
  end

  @doc false
  defp calculate_order_after(section_id, after_id) do
    blocks =
      Block
      |> where([b], b.section_id == ^section_id)
      |> order_by([b], asc: b.order)
      |> Repo.all()

    case Enum.find_index(blocks, &(&1.id == after_id)) do
      nil ->
        calculate_next_order(section_id)

      index ->
        prev_block = Enum.at(blocks, index)
        next_block = Enum.at(blocks, index + 1)

        if is_nil(next_block) do
          prev_block.order + 1024
        else
          div(prev_block.order + next_block.order, 2)
        end
    end
  end

  @doc false
  defp calculate_next_order(section_id) do
    max_order =
      Repo.one(
        from b in Block,
          where: b.section_id == ^section_id,
          select: max(b.order)
      )

    (max_order || 0) + 1024
  end
end
