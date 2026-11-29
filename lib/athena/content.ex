defmodule Athena.Content do
  @moduledoc """
  Public API for the Content context.

  Delegates read operations to specialized internal modules and wraps
  mutating operations to broadcast real-time updates via PubSub.
  """

  alias Athena.Content.{Courses, Sections, Blocks, Library, Policy, Characters, Permalinks}
  alias Athena.Content.{Course, Section, Block}

  defdelegate code_submission_language_available?(id, language), to: Blocks

  defdelegate multicode_options(content, author? \\ false),
    to: Athena.Content.Multicode,
    as: :options

  defdelegate multicode_editor_content(content), to: Athena.Content.Multicode, as: :editor_content

  defdelegate multicode_project(block, answer \\ nil, author? \\ false),
    to: Athena.Content.Multicode,
    as: :project

  defdelegate multicode_answer(block, params, existing, select? \\ false),
    to: Athena.Content.Multicode,
    as: :answer

  def code_challenge(type, content, language \\ nil)

  def code_challenge(type, content, language) when type in [:multicode, "multicode"],
    do: Athena.Content.Multicode.challenge(content, language)

  def code_challenge(_type, content, _language) do
    cs = Athena.Content.CodeChallenge.changeset(%Athena.Content.CodeChallenge{}, content)
    {:ok, Ecto.Changeset.apply_changes(cs)}
  end

  defdelegate media_download_access(user, key), to: Athena.Content.MediaAccess, as: :allowed?
  defdelegate audit_storage_links(), to: Athena.Content.MediaAccess

  defdelegate search_blocks(user, query, opts \\ []), to: Athena.Content.Search, as: :search

  defdelegate resolve_block_permalink(user, block_id, mode \\ :player),
    to: Permalinks,
    as: :resolve_block

  defdelegate resolve_section_permalink(user, section_id, mode \\ :player),
    to: Permalinks,
    as: :resolve_section

  defdelegate list_courses(user, params \\ %{}), to: Courses
  defdelegate list_competitions_by_phase(), to: Courses
  defdelegate get_course(id), to: Courses
  defdelegate get_course(user, id), to: Courses
  defdelegate get_courses_map(ids), to: Courses
  defdelegate search_courses_by_title(user, query, opts \\ []), to: Courses
  defdelegate list_accessible_course_ids(user), to: Courses

  def create_course(user, attrs), do: Courses.create_course(user, attrs) |> notify_subscribers()

  def update_course(user, course, attrs),
    do:
      Courses.update_course(user, course, attrs)
      |> notify_subscribers()
      |> notify_library_access_if_changed(course)

  def soft_delete_course(user, course),
    do:
      Courses.soft_delete_course(user, course) |> notify_subscribers() |> notify_library_access()

  defdelegate can_edit_course?(user, course), to: Courses
  defdelegate read_permission(course), to: Courses
  defdelegate update_permission(course), to: Courses
  defdelegate delete_permission(course), to: Courses

  def share_course(user, course, account_id, role) do
    case Courses.share_course(user, course, account_id, role) do
      {:ok, _share} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "user_courses:#{account_id}", :refresh_courses)
        notify_library_access(result)
        result

      error ->
        error
    end
  end

  def revoke_course_share(user, course, account_id) do
    case Courses.revoke_course_share(user, course, account_id) do
      {:ok, :revoked} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "user_courses:#{account_id}", :refresh_courses)
        notify_library_access(result)
        result

      error ->
        error
    end
  end

  def toggle_course_public(user, course, is_public) do
    case Courses.toggle_course_public(user, course, is_public) do
      {:ok, _course} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "public_courses", :refresh_courses)
        notify_library_access(result)
        result

      error ->
        error
    end
  end

  defdelegate validate_course_copy(user, course_id, title, code), to: Courses

  def duplicate_course(user, course_id, new_title, new_code \\ nil) do
    case Courses.duplicate_course(user, course_id, new_title, new_code) do
      {:ok, _course} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "user_courses:#{user.id}", :refresh_courses)
        result

      error ->
        error
    end
  end

  def retry_course_copy(user, course) do
    case Courses.retry_course_copy(user, course) do
      {:ok, _course} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "user_courses:#{user.id}", :refresh_courses)
        result

      error ->
        error
    end
  end

  defdelegate list_course_shares(course), to: Courses
  defdelegate list_course_workspace_blocks(user, course_id), to: Courses

  def pin_library_block(user, course_id, library_block_id) do
    case Courses.pin_library_block(user, course_id, library_block_id) do
      {:ok, _} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "course_library:#{course_id}", :refresh_library)
        notify_library_access(result)
        result

      error ->
        error
    end
  end

  def unpin_library_block(user, course_id, library_block_id) do
    case Courses.unpin_library_block(user, course_id, library_block_id) do
      {:ok, _} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "course_library:#{course_id}", :refresh_library)
        notify_library_access(result)
        result

      error ->
        error
    end
  end

  defdelegate get_section(user, id), to: Sections
  defdelegate get_section(id), to: Sections

  defdelegate get_course_tree(course_id, user_or_mode \\ :all, overrides \\ [], opts \\ []),
    to: Sections

  defdelegate course_outline(course_id, user_or_mode, overrides \\ [], opts \\ []),
    to: Sections

  defdelegate list_linear_lessons(course_id, user_or_mode \\ :all, overrides \\ [], opts \\ []),
    to: Sections

  def create_section(user, attrs),
    do: Sections.create_section(user, attrs) |> notify_subscribers()

  def update_section(user, section, attrs),
    do: Sections.update_section(user, section, attrs) |> notify_subscribers()

  def delete_section(user, section),
    do: Sections.delete_section(user, section) |> notify_subscribers()

  def reorder_section(user, section, new_index),
    do: Sections.reorder_section(user, section, new_index) |> notify_subscribers()

  defdelegate list_blocks_by_section(section_id, user_or_mode \\ :all), to: Blocks
  defdelegate list_blocks_by_section_ids(ids), to: Blocks
  defdelegate courses_using_survey(survey_id), to: Blocks
  defdelegate survey_usage_counts(survey_ids), to: Blocks
  defdelegate list_block_headers_by_section_ids(ids), to: Blocks
  defdelegate get_block(user, id), to: Blocks
  defdelegate get_block(id), to: Blocks
  defdelegate get_block_header(id), to: Blocks

  defdelegate prepare_media_upload(
                user,
                course_id,
                filename,
                upload_context \\ "course_material"
              ),
              to: Blocks

  defdelegate get_blocks_map(ids), to: Blocks
  defdelegate count_blocks_by_course(course_id), to: Blocks

  def create_block(user, attrs), do: Blocks.create_block(user, attrs) |> notify_subscribers()

  def duplicate_block(user, block),
    do: Blocks.duplicate_block(user, block) |> notify_subscribers()

  def update_block(user, block, attrs),
    do: Blocks.update_block(user, block, attrs) |> notify_subscribers()

  def reorder_block(user, block, new_order),
    do: Blocks.reorder_block(user, block, new_order) |> notify_subscribers()

  def move_block(user, block, new_section_id),
    do: Blocks.move_block(user, block, new_section_id) |> notify_subscribers()

  def delete_block(user, block), do: Blocks.delete_block(user, block) |> notify_subscribers()

  def attach_media_to_block(user, block, meta, file_info),
    do: Blocks.attach_media_to_block(user, block, meta, file_info) |> notify_subscribers()

  def import_library_questions(user, data, format) do
    case Athena.Content.LibraryImport.run(user, data, format) do
      {:ok, %{imported: count}} = result when count > 0 ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "user_library:#{user.id}", :refresh_library)
        result

      result ->
        result
    end
  end

  defdelegate library_filter_params(params), to: Library

  defdelegate library_blocks_access(user, blocks),
    to: Athena.Content.LibraryAccess,
    as: :for_blocks

  defdelegate library_block_access(user, block), to: Athena.Content.LibraryAccess, as: :for_block

  defdelegate can_edit_library_block?(user, block),
    to: Athena.Content.LibraryAccess,
    as: :editable?

  defdelegate preview_library_export(user, params), to: Athena.Content.LibraryExport, as: :preview

  defdelegate export_library_questions(user, params, format, opts \\ []),
    to: Athena.Content.LibraryExport,
    as: :download

  defdelegate list_library_blocks(user, params), to: Library
  defdelegate get_library_block(user, id), to: Library
  defdelegate get_library_block(id), to: Library
  defdelegate list_readable_question_block_ids(user), to: Library
  defdelegate create_library_block(user, attrs), to: Library
  defdelegate duplicate_library_block(user, block), to: Library

  def update_library_block(user, block, attrs),
    do:
      Library.update_library_block(user, block, attrs) |> notify_library_access_if_changed(block)

  defdelegate delete_library_block(user, block), to: Library
  defdelegate generate_exam_questions(course_id, params), to: Library
  defdelegate generate_ticket_questions(course_id, slots, usage), to: Library
  defdelegate pinned_to_any_course?(library_block_id), to: Library

  def duplicate_library_block_for_course(user, course_id, block_id),
    do:
      Library.duplicate_library_block_for_course(user, course_id, block_id)
      |> notify_library_access()

  def share_block(user, block, account_id, role) do
    case Library.share_block(user, block, account_id, role) do
      {:ok, _share} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "user_library:#{account_id}", :refresh_library)
        result

      error ->
        error
    end
  end

  def revoke_block_share(user, block, account_id) do
    case Library.revoke_block_share(user, block, account_id) do
      {:ok, :revoked} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "user_library:#{account_id}", :refresh_library)
        result

      error ->
        error
    end
  end

  def toggle_block_public(user, block, is_public) do
    case Library.toggle_block_public(user, block, is_public) do
      {:ok, _block} = result ->
        Phoenix.PubSub.broadcast(Athena.PubSub, "public_library", :refresh_library)
        result

      error ->
        error
    end
  end

  defdelegate list_block_shares(block), to: Library

  defdelegate list_characters(user, params \\ %{}), to: Characters
  defdelegate all_characters(user), to: Characters
  defdelegate characters_for_picker(user), to: Characters
  defdelegate get_character(user, id), to: Characters
  defdelegate create_character(user, attrs), to: Characters
  defdelegate update_character(user, character, attrs), to: Characters
  defdelegate delete_character(user, character), to: Characters
  defdelegate prepare_avatar_upload(user, filename), to: Characters

  defdelegate can_view?(user_or_mode, item, overrides, opts \\ []), to: Policy

  defp notify_subscribers({:ok, %Course{} = course} = result) do
    broadcast_course_update(course.id)
    result
  end

  defp notify_subscribers({:ok, %Section{} = section} = result) do
    broadcast_course_update(section.course_id)
    result
  end

  defp notify_subscribers({:ok, %Block{} = block} = result) do
    case Sections.get_section(block.section_id) do
      {:ok, section} -> broadcast_course_update(section.course_id)
      _ -> :ok
    end

    result
  end

  defp notify_subscribers(result), do: result

  defp notify_library_access({:ok, _} = result) do
    Phoenix.PubSub.broadcast(Athena.PubSub, "library_access", :refresh_library)
    result
  end

  defp notify_library_access(result), do: result

  defp notify_library_access_if_changed({:ok, updated} = result, previous) do
    fields = [:owner_id, :is_public, :deleted_at, :type]

    if Map.take(updated, fields) != Map.take(previous, fields),
      do: notify_library_access(result),
      else: result
  end

  defp notify_library_access_if_changed(result, _previous), do: result

  defp broadcast_course_update(course_id),
    do: Phoenix.PubSub.broadcast(Athena.PubSub, "course_content:#{course_id}", :refresh_content)
end
