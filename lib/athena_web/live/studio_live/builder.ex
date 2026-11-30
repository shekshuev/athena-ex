defmodule AthenaWeb.StudioLive.Builder do
  @moduledoc """
  The mother of all views: Course Builder Studio.

  Handles the layout and global state for the Sidebar, Canvas, and Inspector.
  Manages the creation, reordering, and metadata updates for both sections
  and content blocks using real-time Phoenix LiveView events.
  """
  use AthenaWeb, :live_view

  alias Athena.Content
  alias Athena.Content.Block
  alias Athena.Execution
  alias Athena.Identity
  alias Athena.Learning
  alias Athena.Media.Config, as: MediaConfig
  alias Athena.Surveys

  on_mount {AthenaWeb.Hooks.Permission, ["courses.read", "competitions.read"]}

  @doc """
  Initializes the LiveView, loading the course, its section tree, and blocks
  for the active section. Configures media upload constraints.
  """
  @spec mount(map(), map(), Phoenix.LiveView.Socket.t()) :: {:ok, Phoenix.LiveView.Socket.t()}
  @impl true
  def mount(%{"id" => course_id}, _session, socket) do
    with {:ok, course} <- Content.get_course(socket.assigns.current_user, course_id),
         role when role != :none <- determine_role(course, socket.assigns.current_user) do
      if connected?(socket) do
        Phoenix.PubSub.subscribe(Athena.PubSub, "builder:#{course.id}")
        Phoenix.PubSub.subscribe(Athena.PubSub, "user_courses:#{socket.assigns.current_user.id}")
        Phoenix.PubSub.subscribe(Athena.PubSub, "public_courses")
      end

      # The static (disconnected) render only shows a skeleton, so it skips the
      # section tree and block list: running those twice per page view (static
      # + connected mount) doubled the builder's query load for no visible
      # gain. Authorization above still runs in both renders.
      sections = if connected?(socket), do: Content.get_course_tree(course.id), else: []
      active_section_id = if sections != [], do: hd(sections).id, else: nil

      blocks =
        if active_section_id, do: Content.list_blocks_by_section(active_section_id), else: []

      {:ok,
       socket
       |> assign(
         loading: not connected?(socket),
         role: role,
         course: course,
         sections: sections,
         active_section_id: nil,
         active_block_id: nil,
         blocks: blocks,
         uploading_for_block: nil,
         uploading_media_type: nil,
         viewing_parent_id: nil,
         moving_section_id: nil,
         moving_block_id: nil,
         quick_nav_open: false,
         section_to_delete: nil,
         block_to_delete: nil,
         saving_block_to_library: nil,
         library_picker_open: false,
         library_blocks: [],
         library_search: "",
         surveys: %{},
         survey_picker_open: false,
         survey_picker_results: [],
         survey_picker_after_id: nil,
         survey_picker_block_id: nil,
         show_media_modal: false,
         active_upload_block_id: nil,
         upload_type: nil,
         library_insert_after_id: nil,
         pending_uploads: %{},
         running_tests: %{},
         hide_mobile_nav: true,
         characters: Content.characters_for_picker(socket.assigns.current_user),
         show_character_modal: false,
         show_link_modal: false,
         link_modal_block_id: nil,
         link_modal_href: nil,
         link_modal_text: nil,
         test_run_session: nil,
         test_run_active_exam: nil
       )}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, gettext("You don't have access to this course."))
         |> push_navigate(to: ~p"/studio/courses")}
    end
  end

  @doc """
  Best-effort cleanup if the builder LiveView goes away (tab closed, crash,
  navigation) while a test run is still open – the modal's own "close"
  handler is the normal path, this is the backstop for when that never
  fires. `Athena.Learning.Workers.TestRunCleanup`'s cron sweep is the real
  backstop for cases even this can't catch (a killed BEAM node, a network
  partition that never delivers the socket's close).
  """
  @impl true
  def terminate(_reason, socket) do
    if session = socket.assigns[:test_run_session] do
      Learning.cleanup_test_run(session)
    end

    :ok
  end

  def handle_info(:refresh_tree, socket) do
    sections = Content.get_course_tree(socket.assigns.course.id)
    {:noreply, assign(socket, sections: sections)}
  end

  @impl true
  def handle_info(:refresh_courses, socket) do
    with {:ok, course} <-
           Content.get_course(socket.assigns.current_user, socket.assigns.course.id),
         new_role when new_role != :none <- determine_role(course, socket.assigns.current_user) do
      socket =
        if new_role != socket.assigns.role do
          put_flash(socket, :info, gettext("Your access level has been updated."))
        else
          socket
        end

      {:noreply, assign(socket, course: course, role: new_role)}
    else
      :none ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Your access to this course was revoked."))
         |> push_navigate(to: courses_index_path(socket.assigns.course))}

      _ ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("This course is no longer available."))
         |> push_navigate(to: courses_index_path(socket.assigns.course))}
    end
  end

  def handle_info({AthenaWeb.StudioLive.CharacterFormComponent, {:saved, _character}}, socket) do
    characters = Content.characters_for_picker(socket.assigns.current_user)

    {:noreply,
     socket
     |> assign(characters: characters, show_character_modal: false)
     |> push_event("characters_updated", %{characters: characters})}
  end

  def handle_info({AthenaWeb.LinkFormComponent, {:apply_link, block_id, href, text}}, socket) do
    {:noreply,
     socket
     |> assign(
       show_link_modal: false,
       link_modal_block_id: nil,
       link_modal_href: nil,
       link_modal_text: nil
     )
     |> push_event("apply_link", %{block_id: block_id, href: href, text: text})}
  end

  def handle_info({AthenaWeb.LinkFormComponent, {:remove_link, block_id}}, socket) do
    {:noreply,
     socket
     |> assign(
       show_link_modal: false,
       link_modal_block_id: nil,
       link_modal_href: nil,
       link_modal_text: nil
     )
     |> push_event("remove_link", %{block_id: block_id})}
  end

  def handle_info(
        {AthenaWeb.StudioLive.AvatarUploadComponent, {:uploaded, %{id: file_id, url: url}}},
        socket
      ) do
    send_update(AthenaWeb.StudioLive.CharacterFormComponent,
      id: :new,
      avatar_file_id: file_id,
      avatar_url: url
    )

    {:noreply, socket}
  end

  def handle_info({AthenaWeb.StudioLive.AvatarUploadComponent, :removed}, socket) do
    send_update(AthenaWeb.StudioLive.CharacterFormComponent,
      id: :new,
      avatar_file_id: nil,
      avatar_url: nil
    )

    {:noreply, socket}
  end

  def handle_info(
        {AthenaWeb.StudioLive.MediaUploadComponent, {:saved, block_id, media_type, results}},
        socket
      ) do
    block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))
    content_map = normalize_content(block.content || %{})

    successful_results =
      results
      |> Enum.filter(&match?({:ok, _}, &1))
      |> Enum.map(fn {:ok, map} -> map end)

    case media_type do
      "tiptap_image" ->
        {:noreply, handle_tiptap_image_upload(socket, block_id, successful_results)}

      _ ->
        {:noreply,
         handle_standard_media_upload(
           socket,
           block,
           content_map,
           results,
           successful_results,
           media_type
         )}
    end
  end

  @impl true
  def handle_info({ref, result}, socket) when is_map_key(socket.assigns.running_tests, ref) do
    {_block_id, updated_tests} = Map.pop(socket.assigns.running_tests, ref)
    Process.demonitor(ref, [:flush])

    socket =
      if result.status == :accepted do
        put_flash(
          socket,
          :info,
          gettext("Success! Block tests passed (Score: %{score})", score: result.score)
        )
      else
        put_flash(
          socket,
          :error,
          gettext("Test Failed! Status: %{status}.", status: result.status)
        )
      end

    {:noreply, assign(socket, :running_tests, updated_tests)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, socket)
      when is_map_key(socket.assigns.running_tests, ref) do
    {_block_id, updated_tests} = Map.pop(socket.assigns.running_tests, ref)

    {:noreply,
     socket
     |> put_flash(:error, gettext("Test execution failed or runner disconnected."))
     |> assign(:running_tests, updated_tests)}
  end

  @impl true
  def handle_info({ref, _result}, socket) when is_reference(ref), do: {:noreply, socket}

  @impl true
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, socket), do: {:noreply, socket}

  # A quiz_exam/ticket_exam started inside the test-run modal must stay
  # inside it - `AthenaWeb.LearnLive.Player`, nested below, sends this
  # instead of navigating (which would take the whole browser to a real
  # page under the instructor's own account, exiting the sandbox) when it
  # would otherwise push_navigate to the exam/ticket route. Swapping which
  # module gets `live_render`'d below achieves the same "go to the exam"
  # step while staying nested.
  @impl true
  def handle_info({:test_run_enter_exam, block_id, block_type}, socket) do
    {:noreply,
     assign(socket, :test_run_active_exam, %{block_id: block_id, block_type: block_type})}
  end

  # The nested exam/ticket LiveView finished (submitted, timed out, or
  # bailed out at mount) and is telling us to swap back to `Player` - see
  # `AthenaWeb.LearnLive.Exam`/`TicketExam`'s own `exit_exam/4`.
  @impl true
  def handle_info({:test_run_exam_finished, flash_type, msg}, socket) do
    {:noreply,
     socket
     |> assign(:test_run_active_exam, nil)
     |> put_flash(flash_type, msg)}
  end

  @impl true
  def handle_params(params, _url, socket) do
    section_id = params["section_id"]
    block_id = params["block_id"]

    current_block_id = socket.assigns.active_block_id

    socket =
      if section_id do
        section = find_section_in_tree(socket.assigns.sections, section_id)

        if section do
          blocks = Content.list_blocks_by_section(section_id)

          socket
          |> assign(:active_section_id, section_id)
          |> assign(:active_block_id, block_id)
          |> assign_blocks(blocks)
          |> assign(:viewing_parent_id, section.parent_id)
          |> maybe_push_scroll(block_id, current_block_id)
        else
          fallback_to_root(socket)
        end
      else
        fallback_to_root(socket)
      end

    {:noreply, socket}
  end

  @doc false
  defp maybe_push_scroll(socket, nil, _current_block_id), do: socket

  defp maybe_push_scroll(socket, new_block_id, current_block_id) do
    if new_block_id != current_block_id do
      push_event(socket, "scroll_to_block", %{id: new_block_id})
    else
      socket
    end
  end

  @doc false
  defp fallback_to_root(socket) do
    sections = socket.assigns.sections
    active_section_id = if sections != [], do: hd(sections).id, else: nil
    blocks = if active_section_id, do: Content.list_blocks_by_section(active_section_id), else: []

    socket
    |> assign(:active_section_id, active_section_id)
    |> assign(:active_block_id, nil)
    |> assign_blocks(blocks)
    |> assign(:viewing_parent_id, nil)
  end

  @impl true
  def handle_event("select_section", %{"id" => id}, socket) do
    {:noreply, push_patch(socket, to: builder_section_path(socket.assigns.course, id))}
  end

  def handle_event("add_section", %{"parent_id" => parent_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      clean_parent_id = if parent_id == "", do: nil, else: parent_id

      attrs = %{
        "title" => gettext("New Lesson"),
        "course_id" => course.id,
        "owner_id" => socket.assigns.current_user.id,
        "parent_id" => clean_parent_id
      }

      case Content.create_section(socket.assigns.current_user, attrs) do
        {:ok, new_section} ->
          updated_sections = Content.get_course_tree(course.id)
          Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)

          {:noreply,
           socket
           |> assign(
             sections: updated_sections,
             active_section_id: new_section.id,
             viewing_parent_id: clean_parent_id
           )
           |> put_flash(:info, gettext("Section added"))
           |> push_patch(to: builder_section_path(course, new_section.id))}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to add section"))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_section", _, socket),
    do:
      handle_event(
        "add_section",
        %{"parent_id" => socket.assigns.viewing_parent_id || ""},
        socket
      )

  def handle_event("update_section_meta", %{"section" => section_params}, socket) do
    id = section_params["id"]
    section_params = strip_unauthorized_engagement_rule(section_params, socket)

    with true <- can_edit?(socket),
         section when not is_nil(section) <- find_section_in_tree(socket.assigns.sections, id),
         {:ok, _} <- Content.update_section(socket.assigns.current_user, section, section_params) do
      updated_sections = Content.get_course_tree(socket.assigns.course.id)

      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "builder:#{socket.assigns.course.id}",
        :refresh_tree
      )

      {:noreply, assign(socket, sections: updated_sections)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("reorder_section", %{"id" => id, "new_index" => new_index}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      section = find_section_in_tree(socket.assigns.sections, id)

      if section do
        {:ok, _} = Content.reorder_section(socket.assigns.current_user, section, new_index)
        updated_sections = Content.get_course_tree(socket.assigns.course.id)
        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, sections: updated_sections)}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("delete_section_click", %{"id" => id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      section = find_section_in_tree(socket.assigns.sections, id)
      Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
      {:noreply, assign(socket, section_to_delete: section)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("confirm_delete_section", _, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      section = socket.assigns.section_to_delete
      parent_id = section.parent_id

      {:ok, _} = Content.delete_section(socket.assigns.current_user, section)
      updated_sections = Content.get_course_tree(socket.assigns.course.id)
      Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)

      redirect_path =
        if parent_id do
          builder_section_path(course, parent_id)
        else
          builder_root_path(course)
        end

      {:noreply,
       socket
       |> put_flash(:info, gettext("Section deleted"))
       |> assign(
         sections: updated_sections,
         section_to_delete: nil
       )
       |> push_patch(to: redirect_path)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_section_delete", _, socket) do
    {:noreply, assign(socket, section_to_delete: nil)}
  end

  def handle_event("drill_down", %{"id" => id}, socket) do
    {:noreply, assign(socket, viewing_parent_id: id)}
  end

  def handle_event("drill_up", %{"id" => current_parent_id}, socket) do
    if current_parent_id == "" do
      {:noreply, assign(socket, viewing_parent_id: nil)}
    else
      current_section = find_section_in_tree(socket.assigns.sections, current_parent_id)
      new_parent_id = if current_section, do: current_section.parent_id, else: nil

      {:noreply, assign(socket, viewing_parent_id: new_parent_id)}
    end
  end

  def handle_event("open_quick_nav", _, socket) do
    {:noreply, assign(socket, quick_nav_open: true)}
  end

  def handle_event("close_quick_nav", _, socket) do
    {:noreply, assign(socket, quick_nav_open: false)}
  end

  def handle_event("jump_to_root", _, socket) do
    {:noreply, assign(socket, viewing_parent_id: nil, quick_nav_open: false)}
  end

  def handle_event("jump_to_section", %{"id" => id}, socket) do
    section = find_section_in_tree(socket.assigns.sections, id)

    if section do
      {:noreply,
       socket
       |> assign(quick_nav_open: false)
       |> push_patch(to: builder_section_path(socket.assigns.course, id))}
    else
      {:noreply, assign(socket, quick_nav_open: false)}
    end
  end

  def handle_event("open_move_modal", %{"id" => id}, socket) do
    if can_edit?(socket) do
      {:noreply, assign(socket, moving_section_id: id)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_move", _, socket) do
    {:noreply, assign(socket, moving_section_id: nil)}
  end

  def handle_event("open_move_block_modal", %{"id" => id}, socket) do
    if can_edit?(socket) do
      {:noreply, assign(socket, moving_block_id: id)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_move_block", _, socket) do
    {:noreply, assign(socket, moving_block_id: nil)}
  end

  def handle_event("start_test_run", %{"section_id" => section_id}, socket) do
    if can_edit?(socket) do
      case Learning.start_test_run(
             socket.assigns.current_user,
             socket.assigns.course.id,
             section_id
           ) do
        {:ok, test_run_session} ->
          {:noreply, assign(socket, test_run_session: test_run_session)}

        {:error, :section_not_playable} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             gettext("This section has no content to test run yet. Add some blocks first.")
           )}

        {:error, _reason} ->
          {:noreply,
           put_flash(socket, :error, gettext("Could not start a test run for this section."))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("close_test_run", _, socket) do
    if session = socket.assigns[:test_run_session] do
      Learning.cleanup_test_run(session)
    end

    {:noreply, assign(socket, test_run_session: nil, test_run_active_exam: nil)}
  end

  def handle_event("move_section", %{"target_id" => target_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      section_id = socket.assigns.moving_section_id
      clean_target_id = if target_id == "root", do: nil, else: target_id

      section = find_section_in_tree(socket.assigns.sections, section_id)

      if section do
        {:ok, _} =
          Content.update_section(socket.assigns.current_user, section, %{
            "parent_id" => clean_target_id
          })

        updated_sections = Content.get_course_tree(socket.assigns.course.id)
        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)

        {:noreply,
         socket
         |> assign(sections: updated_sections, moving_section_id: nil)
         |> put_flash(:info, gettext("Moved successfully"))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("move_block", %{"target_id" => target_id}, socket) do
    course = socket.assigns.course
    block_id = socket.assigns.moving_block_id
    block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

    with true <- can_edit?(socket),
         true <- not is_nil(block),
         {:ok, _} <- Content.move_block(socket.assigns.current_user, block, target_id) do
      updated_blocks = Content.list_blocks_by_section(socket.assigns.active_section_id)
      Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)

      {:noreply,
       socket
       |> assign(blocks: updated_blocks, moving_block_id: nil)
       |> put_flash(:info, gettext("Moved successfully"))
       |> push_patch(to: builder_section_path(course, socket.assigns.active_section_id))}
    else
      {:error, _} ->
        {:noreply,
         socket
         |> assign(moving_block_id: nil)
         |> put_flash(:error, gettext("Could not move this block."))}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_event("select_block", %{"id" => id}, socket) do
    if socket.assigns.active_block_id == id do
      {:noreply, socket}
    else
      {:noreply,
       push_patch(socket,
         to: builder_block_path(socket.assigns.course, socket.assigns.active_section_id, id)
       )}
    end
  end

  @impl true
  def handle_event("deselect_block", _, socket) do
    {:noreply,
     push_patch(socket,
       to: builder_section_path(socket.assigns.course, socket.assigns.active_section_id)
     )}
  end

  def handle_event("move_block_up", %{"id" => id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      blocks = socket.assigns.blocks

      case Enum.find_index(blocks, &(&1.id == id)) do
        nil ->
          {:noreply, socket}

        0 ->
          {:noreply, socket}

        index ->
          block = Enum.at(blocks, index)
          {:ok, _} = Content.reorder_block(socket.assigns.current_user, block, index - 1)
          updated_blocks = Content.list_blocks_by_section(socket.assigns.active_section_id)

          Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
          {:noreply, assign(socket, blocks: updated_blocks)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("move_block_down", %{"id" => id}, socket) do
    blocks = socket.assigns.blocks

    with true <- can_edit?(socket),
         index when not is_nil(index) <- Enum.find_index(blocks, &(&1.id == id)),
         false <- index == length(blocks) - 1 do
      block = Enum.at(blocks, index)
      {:ok, _} = Content.reorder_block(socket.assigns.current_user, block, index + 1)
      updated_blocks = Content.list_blocks_by_section(socket.assigns.active_section_id)

      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "builder:#{socket.assigns.course.id}",
        :refresh_tree
      )

      {:noreply, assign(socket, blocks: updated_blocks)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("copy_block", %{"id" => id}, socket) do
    with true <- can_edit?(socket),
         block when not is_nil(block) <- Enum.find(socket.assigns.blocks, &(&1.id == id)) do
      case Content.duplicate_block(socket.assigns.current_user, block) do
        {:ok, copy} ->
          updated_blocks = Content.list_blocks_by_section(socket.assigns.active_section_id)

          Phoenix.PubSub.broadcast(
            Athena.PubSub,
            "builder:#{socket.assigns.course.id}",
            :refresh_tree
          )

          {:noreply,
           socket
           |> assign(blocks: updated_blocks)
           |> push_patch(
             to:
               builder_block_path(
                 socket.assigns.course,
                 socket.assigns.active_section_id,
                 copy.id
               )
           )}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to duplicate block"))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("add_text_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "text",
        "content" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs)
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_multicode_block", params, socket) do
    if can_edit?(socket) do
      create_and_assign_block(socket, %{
        "type" => "multicode",
        "content" => %{
          "active_language" => "python3",
          "languages" => %{"python3" => %{}},
          "body" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]}
        },
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      })
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_multicode_language", %{"id" => id, "language" => language}, socket) do
    with true <- can_edit?(socket),
         %{type: :multicode} = block <- Enum.find(socket.assigns.blocks, &(&1.id == id)),
         true <- language in Enum.map(Execution.options(), &elem(&1, 1)) and language != "sql",
         content =
           block.content
           |> Content.multicode_editor_content()
           |> Map.drop(~w(initial_code solution_code time_limit memory_limit))
           |> Map.put("active_language", language)
           |> Map.update("languages", %{language => %{}}, &Map.put_new(&1, language, %{})),
         {:ok, updated} <-
           Content.update_block(socket.assigns.current_user, block, %{"content" => content}) do
      {:noreply,
       assign(socket,
         blocks: replace_block(socket.assigns.blocks, updated),
         active_block_changeset: nil
       )}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("add_code_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "code",
        "content" => %{
          "language" => Execution.default_language(),
          "time_limit" => 1.0,
          "memory_limit" => 65_536,
          "initial_code" => "",
          "solution_code" => "",
          "body" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "test_cases" => []
        },
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs)
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_quiz_question_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "quiz_question",
        "content" => %{
          "question_type" => "open",
          "answer_type" => "plain_text",
          "body" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "options" => []
        },
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create quiz block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_quiz_exam_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "quiz_exam",
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"]),
        "content" => %{
          "count" => 10,
          "time_limit" => nil,
          "slots" => [],
          "mandatory_tags" => [],
          "include_tags" => [],
          "exclude_tags" => []
        }
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create assessment session block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_image_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "image",
        "content" => %{"url" => nil, "alt" => "", "caption" => ""},
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create image block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_video_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "video",
        "content" => %{"url" => nil, "poster_url" => nil, "controls" => true},
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create video block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_attachment_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "attachment",
        "content" => %{
          "description" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "files" => []
        },
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create attachment block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_file_assignment_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "file_assignment",
        "content" => %{
          "max_files" => 1,
          "body" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]}
        },
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create file assignment block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_survey_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "survey",
        "content" => %{"survey_id" => params["survey_id"]},
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"])
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create survey block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_survey_picker", params, socket) do
    if can_edit?(socket) do
      {:noreply,
       assign(socket,
         survey_picker_open: true,
         survey_picker_after_id: clean_after_id(params["after_id"]),
         survey_picker_block_id: params["block_id"],
         survey_picker_results: list_pickable_surveys(socket, "")
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close_survey_picker", _params, socket) do
    {:noreply, assign(socket, survey_picker_open: false, survey_picker_block_id: nil)}
  end

  def handle_event("search_surveys", %{"search" => search}, socket) do
    {:noreply, assign(socket, survey_picker_results: list_pickable_surveys(socket, search))}
  end

  # Picking a survey either creates a new block or repoints an existing one -
  # the same picker serves the canvas button and the inspector.
  def handle_event("pick_survey", %{"survey_id" => survey_id}, socket) do
    socket = assign(socket, survey_picker_open: false)

    case socket.assigns.survey_picker_block_id do
      nil ->
        handle_event(
          "add_survey_block",
          %{"survey_id" => survey_id, "after_id" => socket.assigns.survey_picker_after_id},
          socket
        )

      block_id ->
        update_survey_block(socket, block_id, %{"survey_id" => survey_id})
    end
  end

  def handle_event("toggle_survey_results_visible", %{"id" => block_id}, socket) do
    block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))
    current = block && block.content["show_results_to_student"]

    update_survey_block(socket, block_id, %{"show_results_to_student" => !current})
  end

  def handle_event("update_survey_title_override", %{"id" => block_id} = params, socket) do
    update_survey_block(socket, block_id, %{"title_override" => params["title_override"]})
  end

  def handle_event("add_quiz_option", %{"id" => block_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

      if block do
        content_map = normalize_content(block.content || %{})
        options = parse_raw_list(Map.get(content_map, "options", []))

        new_option = %{
          "id" => Ecto.UUID.generate(),
          "text" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "is_correct" => false,
          "explanation" => ""
        }

        new_content = Map.put(content_map, "options", options ++ [new_option])

        {:ok, updated_block} =
          Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove_quiz_option", %{"id" => block_id, "option_id" => option_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

      if block do
        content_map = normalize_content(block.content || %{})
        options = Map.get(content_map, "options", []) |> Enum.reject(&(&1["id"] == option_id))
        new_content = Map.put(content_map, "options", options)

        {:ok, updated_block} =
          Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_quiz_pair", %{"id" => block_id}, socket) do
    with true <- can_edit?(socket),
         block when not is_nil(block) <- Enum.find(socket.assigns.blocks, &(&1.id == block_id)) do
      content_map = normalize_content(block.content || %{})
      pairs = parse_raw_list(Map.get(content_map, "pairs", []))

      new_pair = %{
        "id" => Ecto.UUID.generate(),
        "left" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
        "right" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]}
      }

      new_content = Map.put(content_map, "pairs", pairs ++ [new_pair])
      apply_quiz_pair_update(socket, block, new_content)
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("remove_quiz_pair", %{"id" => block_id, "pair_id" => pair_id}, socket) do
    with true <- can_edit?(socket),
         block when not is_nil(block) <- Enum.find(socket.assigns.blocks, &(&1.id == block_id)) do
      content_map = normalize_content(block.content || %{})
      pairs = Map.get(content_map, "pairs", []) |> Enum.reject(&(&1["id"] == pair_id))
      new_content = Map.put(content_map, "pairs", pairs)
      apply_quiz_pair_update(socket, block, new_content)
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("add_ticket_slot", %{"id" => block_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

      if block do
        content_map = normalize_content(block.content || %{})
        slots = parse_raw_list(Map.get(content_map, "slots", []))

        new_slot = %{
          "id" => Ecto.UUID.generate(),
          "tags" => []
        }

        new_content = Map.put(content_map, "slots", slots ++ [new_slot])

        {:ok, updated_block} =
          Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove_ticket_slot", %{"block_id" => block_id, "slot_id" => slot_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

      if block do
        content_map = normalize_content(block.content || %{})
        slots = Map.get(content_map, "slots", []) |> Enum.reject(&(&1["id"] == slot_id))
        new_content = Map.put(content_map, "slots", slots)

        {:ok, updated_block} =
          Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_quiz_slot", %{"id" => block_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

      if block do
        content_map = normalize_content(block.content || %{})
        slots = parse_raw_list(Map.get(content_map, "slots", []))

        new_slot = %{
          "id" => Ecto.UUID.generate(),
          "tags" => [],
          "count" => 1
        }

        new_content = Map.put(content_map, "slots", slots ++ [new_slot])

        {:ok, updated_block} =
          Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove_quiz_slot", %{"block_id" => block_id, "slot_id" => slot_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

      if block do
        content_map = normalize_content(block.content || %{})
        slots = Map.get(content_map, "slots", []) |> Enum.reject(&(&1["id"] == slot_id))
        new_content = Map.put(content_map, "slots", slots)

        {:ok, updated_block} =
          Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_ticket_exam_block", params, socket) do
    if can_edit?(socket) do
      attrs = %{
        "type" => "ticket_exam",
        "section_id" => socket.assigns.active_section_id,
        "after_id" => clean_after_id(params["after_id"]),
        "content" => %{
          "time_limit" => nil,
          "require_fullscreen" => false,
          "slots" => []
        }
      }

      create_and_assign_block(socket, attrs, gettext("Failed to create ticket assessment block"))
    else
      {:noreply, socket}
    end
  end

  def handle_event("update_quiz_content", %{"block_id" => id} = params, socket) do
    with true <- can_edit?(socket),
         block when not is_nil(block) <- Enum.find(socket.assigns.blocks, &(&1.id == id)) do
      content_map = normalize_content(block.content || %{})

      content_map =
        if correct_answer = params["correct_answer"] do
          Map.put(content_map, "correct_answer", correct_answer)
        else
          content_map
        end

      content_map =
        if opts = params["options"] do
          Map.put(content_map, "options", parse_quiz_options(opts, params["correct_option_id"]))
        else
          content_map
        end

      content_map =
        if pairs = params["pairs"] do
          Map.put(content_map, "pairs", parse_quiz_pairs(pairs))
        else
          content_map
        end

      case Content.update_block(socket.assigns.current_user, block, %{"content" => content_map}) do
        {:ok, updated_block} ->
          Phoenix.PubSub.broadcast(
            Athena.PubSub,
            "builder:#{socket.assigns.course.id}",
            :refresh_tree
          )

          {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}

        {:error, changeset} ->
          in_memory_block = Ecto.Changeset.apply_changes(changeset)

          {:noreply,
           assign(socket, blocks: replace_block(socket.assigns.blocks, in_memory_block))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("update_content", %{"id" => id, "content" => text_content}, socket) do
    with true <- can_edit?(socket),
         block when not is_nil(block) <- Enum.find(socket.assigns.blocks, &(&1.id == id)) do
      content_map = normalize_content(block.content || %{})

      new_content =
        case block.type do
          :attachment -> Map.put(content_map, "description", text_content)
          :quiz_question -> Map.put(content_map, "body", text_content)
          type when type in [:code, :multicode] -> Map.put(content_map, "body", text_content)
          :file_assignment -> Map.put(content_map, "body", text_content)
          _ -> text_content
        end

      {:ok, updated_block} =
        Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "builder:#{socket.assigns.course.id}",
        :refresh_tree
      )

      {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("reorder_block", %{"id" => id, "new_index" => new_index}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == id))

      if block do
        {:ok, _updated_block} =
          Content.reorder_block(socket.assigns.current_user, block, new_index)

        blocks = Content.list_blocks_by_section(socket.assigns.active_section_id)
        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: blocks)}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("update_block_meta", %{"block" => block_params} = params, socket) do
    id = block_params["id"]
    block_params = strip_unauthorized_engagement_rule(block_params, socket)

    with true <- can_edit?(socket),
         block when not is_nil(block) <- Enum.find(socket.assigns.blocks, &(&1.id == id)) do
      content_map = normalize_content(block.content || %{})
      content_overrides = Map.get(block_params, "content", %{})

      content_overrides =
        content_map
        |> apply_quiz_meta_overrides(content_overrides)
        |> apply_exam_meta_overrides(block.type, params)

      new_content = deep_merge(content_map, content_overrides)
      final_params = Map.put(block_params, "content", new_content)

      case Content.update_block(socket.assigns.current_user, block, final_params) do
        {:ok, updated_block} ->
          Phoenix.PubSub.broadcast(
            Athena.PubSub,
            "builder:#{socket.assigns.course.id}",
            :refresh_tree
          )

          {:noreply,
           socket
           |> assign(:active_block_changeset, nil)
           |> assign(blocks: replace_block(socket.assigns.blocks, updated_block))}

        {:error, %Ecto.Changeset{} = changeset} ->
          changeset = %{changeset | action: :update}
          err_msg = format_changeset_errors(changeset)

          {:noreply,
           socket
           |> put_flash(:error, gettext("Validation error: %{err}", err: err_msg))
           |> assign(:active_block_changeset, changeset)}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("delete_block_click", %{"id" => id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == id))
      Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
      {:noreply, assign(socket, block_to_delete: block)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("confirm_delete_block", _, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = socket.assigns.block_to_delete
      {:ok, _} = Content.delete_block(socket.assigns.current_user, block)
      updated_blocks = Enum.reject(socket.assigns.blocks, &(&1.id == block.id))
      Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)

      {:noreply,
       socket
       |> put_flash(:info, gettext("Block deleted"))
       |> assign(blocks: updated_blocks, block_to_delete: nil)
       |> push_patch(to: builder_section_path(course, socket.assigns.active_section_id))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_block_delete", _, socket) do
    if can_edit?(socket) do
      {:noreply, assign(socket, block_to_delete: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("delete_attachment", %{"block_id" => block_id, "url" => url}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

      if block do
        content_map = normalize_content(block.content || %{})
        files = Map.get(content_map, "files", [])
        new_files = Enum.reject(files, &(&1["url"] == url))

        {:ok, updated_block} =
          Content.update_block(socket.assigns.current_user, block, %{
            "content" => Map.put(content_map, "files", new_files)
          })

        Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)
        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "request_media_upload",
        %{"block_id" => block_id, "media_type" => type},
        socket
      ) do
    if can_edit?(socket) do
      {:noreply,
       assign(socket, show_media_modal: true, active_upload_block_id: block_id, upload_type: type)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_media_upload", _, socket) do
    if can_edit?(socket) do
      {:noreply,
       assign(socket, show_media_modal: false, active_upload_block_id: nil, upload_type: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_character_manager", _params, socket) do
    if can_edit?(socket) do
      {:noreply, assign(socket, show_character_modal: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_character_modal", _, socket) do
    {:noreply, assign(socket, show_character_modal: false)}
  end

  def handle_event(
        "open_link_modal",
        %{"block_id" => block_id, "href" => href, "text" => text},
        socket
      ) do
    if can_edit?(socket) do
      {:noreply,
       assign(socket,
         show_link_modal: true,
         link_modal_block_id: block_id,
         link_modal_href: href,
         link_modal_text: text
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_link_modal", _, socket) do
    {:noreply,
     assign(socket,
       show_link_modal: false,
       link_modal_block_id: nil,
       link_modal_href: nil,
       link_modal_text: nil
     )}
  end

  def handle_event("media_upload_clipboard_request", params, socket) do
    if can_edit?(socket) do
      %{
        "file_name" => file_name,
        "file_type" => mime_type,
        "temp_id" => temp_id,
        "file_size" => file_size
      } = params

      bucket = Application.get_env(:athena, Athena.Media)[:bucket] || "athena"

      course_id = socket.assigns.course.id

      unique_id = Ecto.UUID.generate()

      clean_name = file_name |> String.replace(~r/[^a-zA-Z0-9_\-\.]/, "_")
      key = "courses/#{course_id}/#{unique_id}-#{clean_name}"

      case Athena.Media.generate_upload_url(bucket, key) do
        {:ok, upload_url} ->
          path_segments = String.split(key, "/")
          final_url = ~p"/media/#{path_segments}"

          pending = socket.assigns[:pending_uploads] || %{}

          updated_pending =
            Map.put(pending, temp_id, %{
              bucket: bucket,
              key: key,
              original_name: file_name,
              size: file_size,
              mime_type: mime_type,
              final_url: final_url
            })

          {:noreply,
           socket
           |> assign(:pending_uploads, updated_pending)
           |> push_event("media_upload_presigned", %{
             temp_id: temp_id,
             upload_url: upload_url,
             content_type: Athena.Media.upload_content_type(key),
             final_url: final_url
           })}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Could not generate upload URL"))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("media_upload_clipboard_success", params, socket) do
    %{
      "block_id" => block_id,
      "temp_id" => temp_id,
      "final_url" => final_url
    } = params

    pending = socket.assigns[:pending_uploads] || %{}

    with true <- can_edit?(socket),
         {upload_data, updated_pending} when not is_nil(upload_data) <- Map.pop(pending, temp_id),
         file_attrs = %{
           "bucket" => upload_data.bucket,
           "key" => upload_data.key,
           "original_name" => upload_data.original_name,
           "mime_type" => upload_data.mime_type,
           "size" => upload_data.size,
           "context" => "course_material",
           "owner_id" => socket.assigns.current_user.id
         },
         {:ok, _file} <- Athena.Media.create_file(file_attrs) do
      {:noreply,
       socket
       |> assign(:pending_uploads, updated_pending)
       |> push_event("insert_media", %{
         block_id: block_id,
         type: "tiptap_image",
         url: final_url,
         temp_id: temp_id
       })}
    else
      false ->
        {:noreply, socket}

      {nil, _} ->
        {:noreply, socket}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to save media record"))}
    end
  end

  def handle_event("validate_media", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", _, socket) do
    case can_edit?(socket) do
      true ->
        socket = clear_active_uploads(socket, socket.assigns.uploading_media_type)
        {:noreply, assign(socket, uploading_for_block: nil, uploading_media_type: nil)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel-upload", %{"ref" => ref}, socket) do
    if can_edit?(socket) do
      upload_name =
        case to_string(socket.assigns.uploading_media_type) do
          "video" -> :video_upload
          "attachment" -> :attachment_upload
          _ -> :image_upload
        end

      {:noreply, cancel_upload(socket, upload_name, ref)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_library_picker", params, socket) do
    if can_edit?(socket) do
      flop_params = %{"course_id" => socket.assigns.course.id, "pinned_only" => true}

      {:ok, {blocks, _meta}} =
        Content.list_library_blocks(socket.assigns.current_user, flop_params)

      {:noreply,
       assign(socket,
         library_picker_open: true,
         library_blocks: blocks,
         library_search: "",
         library_insert_after_id: clean_after_id(params["after_id"])
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close_library_picker", _, socket) do
    if can_edit?(socket) do
      {:noreply, assign(socket, library_picker_open: false)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("search_library", %{"search" => search}, socket) do
    if can_edit?(socket) do
      flop_params = %{"course_id" => socket.assigns.course.id, "pinned_only" => true}

      flop_params =
        if search != "",
          do:
            Map.put(flop_params, "filters", %{
              "0" => %{"field" => "title", "op" => "ilike_and", "value" => search}
            }),
          else: flop_params

      {:ok, {blocks, _meta}} =
        Content.list_library_blocks(socket.assigns.current_user, flop_params)

      {:noreply, assign(socket, library_blocks: blocks, library_search: search)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("insert_from_library", %{"id" => lib_id}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      {:ok, lib_block} = Content.get_library_block(lib_id)

      attrs = %{
        "type" => Atom.to_string(lib_block.type),
        "content" => lib_block.content,
        "section_id" => socket.assigns.active_section_id,
        "after_id" => socket.assigns.library_insert_after_id
      }

      case Content.create_block(socket.assigns.current_user, attrs) do
        {:ok, block} ->
          updated_blocks = Content.list_blocks_by_section(socket.assigns.active_section_id)
          Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)

          {:noreply,
           socket
           |> assign(
             blocks: updated_blocks,
             library_picker_open: false,
             library_insert_after_id: nil
           )
           |> put_flash(:info, gettext("Block inserted from library!"))
           |> push_patch(
             to: builder_block_path(course, socket.assigns.active_section_id, block.id)
           )}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to insert block"))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_save_library_modal", %{"id" => id}, socket) do
    if can_edit?(socket) do
      block = Enum.find(socket.assigns.blocks, &(&1.id == id))
      {:noreply, assign(socket, saving_block_to_library: block)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("cancel_save_library", _, socket) do
    if can_edit?(socket) do
      {:noreply, assign(socket, saving_block_to_library: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save_to_library", %{"title" => title, "tags_string" => tags_str}, socket) do
    if can_edit?(socket) do
      course = socket.assigns.course
      block = socket.assigns.saving_block_to_library
      content_map = normalize_content(block.content || %{})

      tags =
        tags_str
        |> String.split(",", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))

      attrs = %{
        "title" => title,
        "type" => Atom.to_string(block.type),
        "content" => content_map,
        "tags" => tags,
        "owner_id" => socket.assigns.current_user.id
      }

      case Content.create_library_block(socket.assigns.current_user, attrs) do
        {:ok, lib_block} ->
          Content.pin_library_block(socket.assigns.current_user, course.id, lib_block.id)
          Phoenix.PubSub.broadcast(Athena.PubSub, "builder:#{course.id}", :refresh_tree)

          {:noreply,
           socket
           |> assign(saving_block_to_library: nil)
           |> put_flash(:info, gettext("Saved to library!"))}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to save to library"))}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("add_test_case", %{"id" => block_id}, socket) do
    if can_edit?(socket) do
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))
      content_map = normalize_content(block.content || %{})
      test_cases = parse_raw_list(Map.get(content_map, "test_cases", []))

      new_tc = %{
        "id" => Ecto.UUID.generate(),
        "input" => "",
        "expected_output" => "",
        "weight" => if(test_cases == [], do: 100, else: 0),
        "is_hidden" => false
      }

      new_content = Map.put(content_map, "test_cases", test_cases ++ [new_tc])

      case Content.update_block(socket.assigns.current_user, block, %{"content" => new_content}) do
        {:ok, updated_block} ->
          Phoenix.PubSub.broadcast(
            Athena.PubSub,
            "builder:#{socket.assigns.course.id}",
            :refresh_tree
          )

          {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}

        _ ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("remove_test_case", %{"block_id" => block_id, "tc_id" => tc_id}, socket) do
    if can_edit?(socket) do
      block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))
      content_map = normalize_content(block.content || %{})
      test_cases = parse_raw_list(Map.get(content_map, "test_cases", []))

      new_tc_list = Enum.reject(test_cases, fn tc -> Map.get(tc, "id") == tc_id end)
      new_content = Map.put(content_map, "test_cases", new_tc_list)

      case Content.update_block(socket.assigns.current_user, block, %{"content" => new_content}) do
        {:ok, updated_block} ->
          Phoenix.PubSub.broadcast(
            Athena.PubSub,
            "builder:#{socket.assigns.course.id}",
            :refresh_tree
          )

          {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}

        _ ->
          {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("run_instructor_test", %{"id" => block_id}, socket) do
    with true <- can_edit?(socket),
         block when not is_nil(block) <- Enum.find(socket.assigns.blocks, &(&1.id == block_id)) do
      block = Content.multicode_project(block, nil, true)
      code = block.content["solution_code"] || ""
      test_cases = block.content["test_cases"] || []

      dispatch_test_run(socket, block, code, test_cases)
    else
      _ -> {:noreply, socket}
    end
  end

  defp format_changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        to_string(Keyword.get(opts, String.to_atom(key), key))
      end)
    end)
    |> flatten_errors()
    |> Enum.map_join(", ", fn {k, v} -> "#{k} #{v}" end)
  end

  defp flatten_errors(errors) when is_map(errors) do
    Enum.flat_map(errors, fn
      {k, v} when is_list(v) ->
        [{k, Enum.join(v, "; ")}]

      {k, v} when is_map(v) ->
        flatten_errors(v) |> Enum.map(fn {sub_k, sub_v} -> {"#{k}.#{sub_k}", sub_v} end)
    end)
  end

  defp dispatch_test_run(socket, _block, "", _test_cases) do
    {:noreply, put_flash(socket, :error, gettext("Please write a Reference Solution first!"))}
  end

  defp dispatch_test_run(socket, block, code, test_cases) do
    is_sql = block.content["language"] == "sql"

    if not is_sql and test_cases == [] do
      {:noreply,
       put_flash(socket, :warning, gettext("Add at least one Test Case before testing."))}
    else
      challenge =
        Ecto.Changeset.apply_changes(
          Athena.Content.CodeChallenge.changeset(
            %Athena.Content.CodeChallenge{},
            block.content
          )
        )

      case Execution.pick_runner(challenge.language) do
        :error ->
          {:noreply, put_flash(socket, :error, gettext("Runner node is not connected!"))}

        {:ok, runner_pid} ->
          box_id = System.unique_integer([:positive, :monotonic]) |> rem(10_000)

          task =
            Task.Supervisor.async_nolink(
              runner_pid,
              Execution,
              :verify,
              [code, challenge, box_id]
            )

          updated_tests = Map.put(socket.assigns.running_tests, task.ref, block.id)

          {:noreply,
           socket
           |> assign(:running_tests, updated_tests)
           |> put_flash(:info, gettext("Testing reference solution... Please wait."))}
      end
    end
  end

  @doc false
  defp build_new_content(content_map, "attachment", successful_results) do
    Map.put(content_map, "files", Map.get(content_map, "files", []) ++ successful_results)
  end

  @doc false
  defp build_new_content(content_map, _media_type, successful_results) do
    case List.first(successful_results) do
      nil -> content_map
      file_map -> Map.put(content_map, "url", file_map["url"])
    end
  end

  @doc false
  defp reset_upload_state(socket) do
    assign(socket, show_media_modal: false, active_upload_block_id: nil, upload_type: nil)
  end

  @doc false
  defp put_upload_flash(socket, error_count) when error_count > 0 do
    put_flash(
      socket,
      :error,
      gettext("Failed to save %{count} file(s)", count: error_count)
    )
  end

  @doc false
  defp put_upload_flash(socket, _error_count) do
    put_flash(socket, :info, gettext("Media uploaded successfully!"))
  end

  defp handle_tiptap_image_upload(socket, block_id, successful_results) do
    socket = reset_upload_state(socket)

    case List.first(successful_results) do
      nil ->
        put_flash(socket, :error, gettext("Failed to upload image"))

      file_map ->
        socket
        |> push_event("insert_media", %{
          block_id: block_id,
          url: file_map["url"],
          type: "tiptap_image"
        })
        |> put_flash(:info, gettext("Image inserted into text!"))
    end
  end

  defp handle_standard_media_upload(
         socket,
         block,
         content_map,
         results,
         successful_results,
         media_type
       ) do
    new_content = build_new_content(content_map, media_type, successful_results)

    {:ok, updated_block} =
      Content.update_block(socket.assigns.current_user, block, %{"content" => new_content})

    error_count = length(results) - length(successful_results)

    socket
    |> assign(
      blocks: replace_block(socket.assigns.blocks, updated_block),
      show_media_modal: false,
      active_upload_block_id: nil,
      upload_type: nil
    )
    |> put_upload_flash(error_count)
  end

  @impl true
  def render(%{loading: true} = assigns) do
    ~H"""
    <div
      class="hidden lg:flex fixed inset-0 pt-16 lg:pt-0 z-50 bg-base-200"
      aria-busy="true"
      aria-label={gettext("Loading course...")}
    >
      <div class="w-64 xl:w-80 flex flex-col bg-base-100 border-r border-base-300 shrink-0 z-10 p-4">
        <.loading_skeleton
          id="builder-sidebar-loading"
          rows={6}
          variant={:blocks}
          class="space-y-2"
          item_class="h-9"
        />
      </div>

      <div class="flex-1 min-w-0 overflow-hidden p-8">
        <div class="max-w-3xl mx-auto space-y-4">
          <div class="h-8 w-1/3 bg-base-300 rounded-sm motion-safe:animate-pulse"></div>
          <.loading_skeleton id="builder-loading" rows={3} item_class="p-6" />
        </div>
      </div>
    </div>
    """
  end

  def render(assigns) do
    active_section = find_section_in_tree(assigns.sections, assigns.active_section_id)
    active_block = Enum.find(assigns.blocks, &(&1.id == assigns.active_block_id))

    current_parent = find_section(assigns.sections, assigns.viewing_parent_id)
    breadcrumbs = build_breadcrumbs(assigns.sections, current_parent || active_section)

    assigns =
      assigns
      |> assign(
        active_section: active_section,
        active_block: active_block,
        breadcrumbs: breadcrumbs,
        image_types_str: MediaConfig.format_extensions("image"),
        video_types_str: MediaConfig.format_extensions("video"),
        attachment_types_str: MediaConfig.format_extensions("attachment"),
        block_mode: if(assigns.role in [:owner, :writer], do: :edit, else: :preview)
      )

    ~H"""
    <div class="hidden lg:flex fixed inset-0 pt-16 lg:pt-0 z-50 bg-base-200">
      <div class="w-64 xl:w-80 flex flex-col bg-base-100 border-r border-base-300 shrink-0 z-10">
        <div class="flex-1 overflow-hidden p-0">
          <.live_component
            module={AthenaWeb.StudioLive.Builder.StructureSidebarComponent}
            id="structure-sidebar"
            sections={@sections}
            active_section_id={@active_section_id}
            viewing_parent_id={@viewing_parent_id}
            role={@role}
            course={@course}
            close_path={courses_index_path(@course)}
          />
        </div>
      </div>

      <div class="flex-1 min-w-0 flex flex-col relative overflow-hidden bg-base-200">
        <%!-- `--sticky-offset` keeps a block editor's own sticky toolbar clear of the canvas header --%>
        <div class="flex-1 overflow-y-auto p-8 relative" style="--sticky-offset: 2.5rem">
          <div class="max-w-3xl mx-auto min-h-full min-w-0 flex flex-col gap-4">
            <.live_component
              module={AthenaWeb.StudioLive.Builder.CanvasComponent}
              id="canvas-component"
              blocks={if @test_run_session, do: [], else: @blocks}
              active_section={@active_section}
              active_section_id={@active_section_id}
              active_block_id={@active_block_id}
              mode={@block_mode}
              viewing_parent_id={@viewing_parent_id}
              breadcrumbs={@breadcrumbs}
              characters={@characters}
              surveys={@surveys}
            />
          </div>
        </div>
      </div>

      <div
        :if={@role in [:owner, :writer]}
        class="w-64 xl:w-80 flex flex-col bg-base-100 border-l border-base-300 shrink-0 z-10"
      >
        <div class="flex-1 overflow-hidden p-0">
          <.live_component
            module={AthenaWeb.StudioLive.Builder.InspectorComponent}
            id="inspector-component"
            current_user={@current_user}
            course={@course}
            active_section={@active_section}
            active_block={@active_block}
            block_changeset={assigns[:active_block_changeset]}
          />
        </div>
      </div>

      <%= if @show_media_modal do %>
        <.live_component
          module={AthenaWeb.StudioLive.MediaUploadComponent}
          id="media-uploader"
          block_id={@active_upload_block_id}
          upload_type={@upload_type}
          current_user={@current_user}
          course_id={@course.id}
        />
      <% end %>

      <.modal
        :if={@show_character_modal}
        id="character-modal"
        show={true}
        title={gettext("New Character")}
        on_cancel={JS.push("cancel_character_modal")}
      >
        <.live_component
          module={AthenaWeb.StudioLive.CharacterFormComponent}
          id={:new}
          action={:new}
          character={%Athena.Content.Character{}}
          current_user={@current_user}
          on_cancel={JS.push("cancel_character_modal")}
        />
      </.modal>

      <.modal
        :if={@show_link_modal}
        id="link-modal"
        show={true}
        title={gettext("Link")}
        on_cancel={JS.push("cancel_link_modal")}
      >
        <.live_component
          module={AthenaWeb.LinkFormComponent}
          id="link-form"
          block_id={@link_modal_block_id}
          href={@link_modal_href}
          text={@link_modal_text}
          on_cancel={JS.push("cancel_link_modal")}
        />
      </.modal>

      <AthenaWeb.TestRunComponents.test_run_modal
        :if={@test_run_session}
        socket={@socket}
        session={@test_run_session}
        active_exam={@test_run_active_exam}
      />

      <.modal
        :if={@moving_section_id}
        id="move-section-modal"
        show={true}
        title={gettext("Move to...")}
        on_cancel={JS.push("cancel_move")}
      >
        <div class="max-h-[60vh] overflow-y-auto -mx-6 px-6 py-2">
          <.button
            type="button"
            phx-click="move_section"
            phx-value-target_id="root"
            class="w-full justify-start px-3 py-2 hover:bg-base-200 rounded-sm flex items-center gap-2 text-sm transition-colors font-medium mb-2 border-b border-base-300 text-base-content"
          >
            <.icon name="hero-home" class="size-4 text-primary" />
            <span class="truncate">{gettext("Course Root (Top Level)")}</span>
          </.button>

          <.folder_tree_options sections={@sections} moving_section_id={@moving_section_id} />
        </div>
      </.modal>

      <.modal
        :if={@moving_block_id}
        id="move-block-modal"
        show={true}
        title={gettext("Move to...")}
        on_cancel={JS.push("cancel_move_block")}
      >
        <div
          id="move-block-scroll"
          phx-hook="ScrollToCurrentSection"
          class="max-h-[60vh] overflow-y-auto -mx-6 px-6 py-2"
        >
          <.folder_tree_options
            sections={@sections}
            moving_section_id={@active_section_id}
            event="move_block"
          />
        </div>
      </.modal>

      <.modal
        :if={@quick_nav_open}
        id="quick-nav-modal"
        show={true}
        title={gettext("Course Map")}
        on_cancel={JS.push("close_quick_nav")}
      >
        <div class="max-h-[60vh] overflow-y-auto -mx-6 px-6 py-2">
          <.button
            type="button"
            phx-click="jump_to_root"
            class="w-full justify-start px-3 py-2 hover:bg-base-200 rounded-sm flex items-center gap-2 text-sm transition-colors font-medium mb-2 border-b border-base-300 text-base-content"
          >
            <.icon name="hero-home" class="size-4 text-primary" />
            <span class="truncate">{gettext("View Root Level")}</span>
          </.button>

          <.quick_nav_tree sections={@sections} active_section_id={@active_section_id} />
        </div>
      </.modal>

      <.modal
        :if={@section_to_delete}
        id="delete-section-modal"
        show={true}
        title={gettext("Delete Lesson")}
        description={
          gettext("Are you sure you want to delete '%{title}'? This action cannot be undone.",
            title: @section_to_delete.title
          )
        }
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_section_delete")}
        on_confirm={JS.push("confirm_delete_section")}
      />

      <.modal
        :if={@block_to_delete}
        id="delete-block-modal"
        show={true}
        title={gettext("Delete Block")}
        description={gettext("Remove this content block from the lesson?")}
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_block_delete")}
        on_confirm={JS.push("confirm_delete_block")}
      />

      <.slide_over
        id="survey-picker-slideover"
        show={@survey_picker_open}
        title={gettext("Choose a survey")}
        on_close={JS.push("close_survey_picker")}
      >
        <div class="flex flex-col h-full -m-6">
          <div class="p-6 border-b border-base-300 shrink-0 bg-base-100 sticky z-10">
            <.form
              for={nil}
              id="survey-search-form"
              phx-change="search_surveys"
              phx-submit="search_surveys"
            >
              <div class="relative">
                <.icon
                  name="hero-magnifying-glass"
                  class="absolute left-3 top-1/2 -translate-y-1/2 size-5 text-base-content/40"
                />
                <input
                  type="text"
                  name="search"
                  placeholder={gettext("Search surveys...")}
                  class="input w-full pl-10"
                  phx-debounce="300"
                  autocomplete="off"
                />
              </div>
            </.form>
          </div>

          <div class="flex-1 overflow-y-auto">
            <button
              :for={survey <- @survey_picker_results}
              type="button"
              phx-click="pick_survey"
              phx-value-survey_id={survey.id}
              id={"pick-survey-option-#{survey.id}"}
              class="w-full text-left flex items-center justify-between gap-4 py-5 px-6 border-b border-base-200 transition-all hover:bg-base-200/50"
            >
              <div class="min-w-0">
                <p class="font-bold truncate">{survey.title}</p>
                <p class="text-xs text-base-content/50 mt-0.5">{survey.status}</p>
              </div>
              <.icon name="hero-plus" class="size-5 shrink-0 text-primary" />
            </button>

            <.empty_state
              :if={@survey_picker_results == []}
              icon="hero-clipboard-document-list"
              title={gettext("No surveys to choose from")}
              description={gettext("Create one in Studio first, then come back to add it here.")}
            />
          </div>
        </div>
      </.slide_over>

      <.slide_over
        id="library-picker-slideover"
        show={@library_picker_open}
        title={gettext("Course Library")}
        on_close={JS.push("close_library_picker")}
      >
        <div class="flex flex-col h-full -m-6">
          <div class="p-6 border-b border-base-300 shrink-0 bg-base-100 sticky z-10">
            <.form
              for={nil}
              id="library-search-form"
              phx-change="search_library"
              phx-submit="search_library"
            >
              <div class="relative">
                <.icon
                  name="hero-magnifying-glass"
                  class="absolute left-3 top-1/2 -translate-y-1/2 size-5 text-base-content/40"
                />
                <input
                  type="text"
                  name="search"
                  value={@library_search}
                  placeholder={gettext("Search pinned blocks...")}
                  class="input w-full pl-10 transition-all"
                  phx-debounce="300"
                  autocomplete="off"
                />
              </div>
            </.form>
          </div>

          <div class="flex-1 overflow-y-auto">
            <button
              :for={lib_block <- @library_blocks}
              type="button"
              phx-click="insert_from_library"
              phx-value-id={lib_block.id}
              class="w-full text-left group flex items-center justify-between py-5 px-6 border-b border-base-200 transition-all hover:border-base-content/40"
            >
              <div class="flex items-center gap-4 w-full min-w-0">
                <.icon
                  name="hero-document-text"
                  class="size-5 text-base-content/30 group-hover:text-primary transition-colors shrink-0"
                />

                <div class="flex-1 min-w-0">
                  <div class="flex items-center gap-2 mb-1">
                    <.type_badge type={lib_block.type} />
                  </div>
                  <h4 class="text-base font-bold text-base-content group-hover:text-primary transition-colors leading-tight truncate">
                    {lib_block.title}
                  </h4>
                  <div :if={(lib_block.tags || []) != []} class="flex flex-wrap gap-1 mt-1.5">
                    <span
                      :for={tag <- lib_block.tags}
                      class="text-[10px] font-bold uppercase tracking-widest text-base-content/40"
                    >
                      #{tag}
                    </span>
                  </div>
                </div>
              </div>
            </button>

            <div
              :if={@library_blocks == []}
              class="flex flex-col items-center justify-center py-12 px-4 text-center"
            >
              <div class="size-16 rounded-sm bg-base-200 flex items-center justify-center mb-4">
                <.icon name="hero-archive-box" class="size-8 text-base-content/20" />
              </div>
              <h3 class="font-bold text-base-content text-lg">{gettext("No blocks found")}</h3>
              <p class="text-sm text-base-content/50 mt-2">
                <%= if @library_search == "" do %>
                  {gettext("This course library is empty. Pin templates from the main library first.")}
                <% else %>
                  {gettext("No pinned blocks match your search query.")}
                <% end %>
              </p>
              <.link
                :if={@library_search == ""}
                navigate={~p"/studio/courses/#{@course.id}/library"}
                class="btn btn-primary btn-sm mt-6"
              >
                {gettext("Manage Course Library")}
              </.link>
            </div>
          </div>
        </div>
      </.slide_over>

      <.modal
        :if={@saving_block_to_library}
        id="save-library-modal"
        show={true}
        title={gettext("Save to Library")}
        on_cancel={JS.push("cancel_save_library")}
      >
        <.form for={nil} phx-submit="save_to_library" class="space-y-4">
          <.input type="text" name="title" value="" label={gettext("Template Title")} required />
          <.input
            type="text"
            name="tags_string"
            value=""
            label={gettext("Tags (comma separated)")}
            placeholder="elixir, hard, quiz"
          />
          <div class="modal-action">
            <.button type="button" class="btn btn-outline" phx-click="cancel_save_library">
              {gettext("Cancel")}
            </.button>
            <.button type="submit" class="btn btn-primary" phx-disable-with={gettext("Saving...")}>
              {gettext("Save Template")}
            </.button>
          </div>
        </.form>
      </.modal>
    </div>

    <div class="flex lg:hidden h-screen w-full items-center justify-center bg-base-200 p-8 text-center relative z-50">
      <div class="max-w-md space-y-4">
        <.icon name="hero-computer-desktop" class="size-20 text-primary mx-auto opacity-50 mb-6" />
        <h2 class="text-3xl font-black font-display tracking-tight text-base-content">
          {gettext("Screen too small")}
        </h2>
        <p class="text-base-content/60 text-lg mb-8">
          {gettext(
            "The Course Builder requires a desktop or tablet screen to work comfortably. Please open this page on a larger device."
          )}
        </p>
        <.link
          navigate={courses_index_path(@course)}
          class="btn btn-primary mt-4 w-full min-h-12 h-12"
        >
          {gettext("Back to Courses")}
        </.link>
      </div>
    </div>
    """
  end

  @doc false
  defp normalize_content(%{__struct__: _} = struct) do
    struct |> Map.from_struct() |> normalize_content()
  end

  defp normalize_content(%{"languages" => _} = content),
    do: Content.multicode_editor_content(content)

  defp normalize_content(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), normalize_content(v)} end)
  end

  defp normalize_content(list) when is_list(list) do
    Enum.map(list, &normalize_content/1)
  end

  defp normalize_content(value), do: value

  @doc false
  defp find_section_in_tree(_, nil), do: nil

  defp find_section_in_tree(sections, id) do
    Enum.find_value(sections, fn section ->
      if section.id == id do
        section
      else
        find_section_in_tree(section.children || [], id)
      end
    end)
  end

  @doc false
  defp replace_block(blocks, updated_block) do
    Enum.map(blocks, fn
      %Block{id: id} when id == updated_block.id -> updated_block
      b -> b
    end)
  end

  @doc """
  Recursive component to render a folder tree for the Move To modal.

  Shared by the section and block "Move to..." modals - `event` picks
  which `phx-click` a row fires (`move_section` or `move_block`);
  `moving_section_id` identifies the section being moved or the block's
  current section. The block modal marks that section and keeps its
  children available as destinations.
  """
  attr :sections, :list, required: true
  attr :moving_section_id, :string, default: nil
  attr :event, :string, default: "move_section"
  attr :level, :integer, default: 0

  def folder_tree_options(assigns) do
    ~H"""
    <div class="space-y-0.5">
      <div
        :for={section <- @sections}
        :if={section.id != @moving_section_id or @event == "move_block"}
      >
        <%= if section.id == @moving_section_id do %>
          <div
            aria-current="location"
            class="w-full px-3 py-2 rounded-sm flex items-center gap-2 text-sm bg-primary/10 text-primary"
            style={"padding-left: #{(@level * 1.5) + 0.75}rem;"}
          >
            <.icon name="hero-folder" class="size-4 shrink-0" />
            <span class="truncate">{section.title}</span>
          </div>
        <% else %>
          <.button
            type="button"
            phx-click={@event}
            phx-value-target_id={section.id}
            class="w-full justify-start px-3 py-2 hover:bg-base-200 rounded-sm flex items-center gap-2 text-sm transition-colors group bg-transparent border-none text-base-content font-normal"
            style={"padding-left: #{(@level * 1.5) + 0.75}rem;"}
          >
            <.icon
              name="hero-folder"
              class="size-4 text-base-content/40 group-hover:text-primary transition-colors"
            />
            <span class="truncate">{section.title}</span>
          </.button>
        <% end %>

        <.folder_tree_options
          :if={section.children != []}
          sections={section.children}
          moving_section_id={@moving_section_id}
          event={@event}
          level={@level + 1}
        />
      </div>
    </div>
    """
  end

  @doc """
  Recursive component to render the quick navigation tree.
  """
  def quick_nav_tree(assigns) do
    assigns = assign_new(assigns, :level, fn -> 0 end)

    ~H"""
    <div class="space-y-0.5">
      <div :for={section <- @sections}>
        <.button
          type="button"
          phx-click="jump_to_section"
          phx-value-id={section.id}
          class={[
            "w-full justify-start px-3 py-2 rounded-sm flex items-center gap-2 text-sm transition-colors group bg-transparent border-none font-normal",
            @active_section_id == section.id && "bg-primary/10 text-primary font-bold",
            @active_section_id != section.id && "hover:bg-base-200 text-base-content/80"
          ]}
          style={"padding-left: #{(@level * 1.5) + 0.75}rem;"}
        >
          <.icon
            name={if section.children == [], do: "hero-document", else: "hero-folder"}
            class={[
              "size-4 transition-colors shrink-0",
              @active_section_id == section.id && "text-primary",
              @active_section_id != section.id && "text-base-content/40 group-hover:text-primary"
            ]}
          />
          <span class="truncate">{section.title}</span>
        </.button>

        <.quick_nav_tree
          :if={section.children != []}
          sections={section.children}
          active_section_id={@active_section_id}
          level={@level + 1}
        />
      </div>
    </div>
    """
  end

  defp type_badge(assigns) do
    ~H"""
    <.badge tone="neutral" class="uppercase tracking-widest text-[10px]">
      {if @type == :multicode,
        do: gettext("Multicode"),
        else: Atom.to_string(@type) |> String.replace("_", " ")}
    </.badge>
    """
  end

  defp create_and_assign_block(socket, attrs, error_msg \\ gettext("Failed to create block")) do
    full_attrs = Map.put(attrs, "visibility", :inherit)

    case Content.create_block(socket.assigns.current_user, full_attrs) do
      {:ok, block} ->
        updated_blocks = Content.list_blocks_by_section(socket.assigns.active_section_id)

        {:noreply,
         socket
         |> assign_blocks(updated_blocks)
         |> push_patch(
           to:
             builder_block_path(
               socket.assigns.course,
               socket.assigns.active_section_id,
               block.id
             )
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, error_msg)}
    end
  end

  defp clean_after_id(nil), do: nil
  defp clean_after_id(""), do: nil
  defp clean_after_id(id), do: id

  defp parse_quiz_options(opts, correct_id) do
    opts
    |> Enum.sort_by(fn {k, _} -> String.to_integer(k) end)
    |> Enum.map(fn {_, v} ->
      is_correct =
        if correct_id do
          v["id"] == correct_id
        else
          v["is_correct"] in ["true", true]
        end

      text_map =
        case Jason.decode(v["text"]) do
          {:ok, decoded} ->
            decoded

          _ ->
            %{
              "type" => "doc",
              "content" => [
                %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => v["text"]}]}
              ]
            }
        end

      %{v | "is_correct" => is_correct, "text" => text_map}
    end)
  end

  defp apply_quiz_pair_update(socket, block, new_content) do
    case Content.update_block(socket.assigns.current_user, block, %{"content" => new_content}) do
      {:ok, updated_block} ->
        Phoenix.PubSub.broadcast(
          Athena.PubSub,
          "builder:#{socket.assigns.course.id}",
          :refresh_tree
        )

        {:noreply, assign(socket, blocks: replace_block(socket.assigns.blocks, updated_block))}

      {:error, _changeset} ->
        {:noreply, socket}
    end
  end

  defp parse_quiz_pairs(pairs) do
    pairs
    |> Enum.sort_by(fn {k, _} -> String.to_integer(k) end)
    |> Enum.map(fn {_, v} ->
      %{
        "id" => v["id"],
        "left" => decode_pair_text(v["left"]),
        "right" => decode_pair_text(v["right"])
      }
    end)
  end

  defp decode_pair_text(text) do
    case Jason.decode(text) do
      {:ok, decoded} ->
        decoded

      _ ->
        %{
          "type" => "doc",
          "content" => [
            %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => text}]}
          ]
        }
    end
  end

  defp apply_quiz_meta_overrides(original_content, overrides) do
    overrides
    |> apply_exact_match_default(original_content)
    |> apply_matching_default(original_content)
    |> apply_single_choice_fix(original_content)
    |> apply_case_sensitive_fix()
  end

  defp apply_exact_match_default(overrides, original) do
    if overrides["question_type"] == "exact_match" and original["correct_answer"] in [nil, ""] do
      Map.put(overrides, "correct_answer", "flag{...}")
    else
      overrides
    end
  end

  defp apply_matching_default(overrides, original) do
    if overrides["question_type"] == "matching" and length(original["pairs"] || []) < 2 do
      Map.put(overrides, "pairs", [
        %{
          "id" => Ecto.UUID.generate(),
          "left" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "right" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]}
        },
        %{
          "id" => Ecto.UUID.generate(),
          "left" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "right" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]}
        }
      ])
    else
      overrides
    end
  end

  defp apply_single_choice_fix(
         %{"question_type" => "single"} = overrides,
         %{"question_type" => "multiple"} = original
       ) do
    opts = original["options"] || []

    {new_opts, _} = Enum.map_reduce(opts, false, &enforce_single_correct/2)

    Map.put(overrides, "options", new_opts)
  end

  defp apply_single_choice_fix(overrides, _original), do: overrides

  defp enforce_single_correct(opt, found_correct) do
    is_correct = opt["is_correct"] in ["true", true]

    if is_correct and not found_correct do
      {%{opt | "is_correct" => true}, true}
    else
      {%{opt | "is_correct" => false}, found_correct}
    end
  end

  defp apply_case_sensitive_fix(overrides) do
    if Map.has_key?(overrides, "case_sensitive") do
      Map.put(overrides, "case_sensitive", overrides["case_sensitive"] in ["true", true])
    else
      overrides
    end
  end

  defp apply_exam_meta_overrides(overrides, :quiz_exam, block_params) do
    content_params =
      get_in(block_params, ["library_block", "content"]) ||
        get_in(block_params, ["block", "content"]) ||
        %{}

    overrides =
      case Map.fetch(content_params, "slots") do
        {:ok, raw_slots} -> Map.put(overrides, "slots", parse_raw_slots(raw_slots))
        :error -> overrides
      end

    overrides
    |> parse_and_put_tags(block_params, "tags_mandatory", "mandatory_tags")
    |> parse_and_put_tags(block_params, "tags_include", "include_tags")
    |> parse_and_put_tags(block_params, "tags_exclude", "exclude_tags")
  end

  defp apply_exam_meta_overrides(overrides, :ticket_exam, block_params) do
    content_params =
      get_in(block_params, ["library_block", "content"]) ||
        get_in(block_params, ["block", "content"]) ||
        %{}

    case Map.fetch(content_params, "slots") do
      {:ok, raw_slots} -> Map.put(overrides, "slots", parse_raw_slots(raw_slots))
      :error -> overrides
    end
  end

  defp apply_exam_meta_overrides(overrides, _, _), do: overrides

  defp parse_raw_slots(raw_slots) when is_map(raw_slots) and not is_struct(raw_slots) do
    raw_slots
    |> Enum.sort_by(fn {k, _} -> String.to_integer(k) end)
    |> Enum.map(fn {_, v} ->
      %{"id" => v["id"], "tags" => parse_tags(v["tags_string"])}
      |> maybe_put_slot_count(v["count"])
    end)
  end

  defp parse_raw_slots(raw_slots) when is_list(raw_slots), do: raw_slots
  defp parse_raw_slots(_), do: []

  defp maybe_put_slot_count(slot, nil), do: slot

  defp maybe_put_slot_count(slot, count_string) do
    case Integer.parse(count_string) do
      {count, _} -> Map.put(slot, "count", count)
      :error -> slot
    end
  end

  defp parse_and_put_tags(overrides, params, param_key, content_key) do
    if Map.has_key?(params, param_key) do
      Map.put(overrides, content_key, parse_tags(params[param_key]))
    else
      overrides
    end
  end

  defp parse_tags(nil), do: []

  defp parse_tags(tags_string) do
    tags_string
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp determine_role(course, user) do
    shares = Content.list_course_shares(course)

    cond do
      course.owner_id == user.id -> :owner
      share = Enum.find(shares, &(&1.account_id == user.id)) -> share.role
      Identity.can?(user, Content.update_permission(course), course) -> :owner
      course.is_public -> :reader
      true -> :none
    end
  end

  # `Builder` is mounted from both `/studio/courses/:id/builder/...`
  # (regular courses) and `/studio/competitions/:id/builder/...`
  # (competitions), so every redirect/patch built here must stay on
  # whichever side the loaded `@course.type` belongs to.
  defp courses_index_path(%{type: :competition}), do: ~p"/studio/competitions"
  defp courses_index_path(_course), do: ~p"/studio/courses"

  defp builder_root_path(%{type: :competition, id: id}),
    do: ~p"/studio/competitions/#{id}/builder"

  defp builder_root_path(%{id: id}), do: ~p"/studio/courses/#{id}/builder"

  # Public - also called by `Athena.Content.Permalinks` to resolve a
  # shareable `/go/...` link into the Builder for whoever can edit this
  # course, without re-deriving the competition-vs-course branching.
  @doc false
  def builder_section_path(%{type: :competition, id: id}, section_id),
    do: ~p"/studio/competitions/#{id}/builder/sections/#{section_id}"

  def builder_section_path(%{id: id}, section_id),
    do: ~p"/studio/courses/#{id}/builder/sections/#{section_id}"

  @doc false
  def builder_block_path(%{type: :competition, id: id}, section_id, block_id),
    do: ~p"/studio/competitions/#{id}/builder/sections/#{section_id}/blocks/#{block_id}"

  def builder_block_path(%{id: id}, section_id, block_id),
    do: ~p"/studio/courses/#{id}/builder/sections/#{section_id}/blocks/#{block_id}"

  defp can_edit?(socket), do: socket.assigns.role in [:owner, :writer]

  # Only surveys the author may actually read: the picker must not become a
  # directory of other people's feedback forms.
  # Every path that sets `:blocks` goes through here, so the referenced
  # surveys can never drift out of step with the blocks referencing them.
  defp assign_blocks(socket, blocks) do
    socket
    |> assign(:blocks, blocks)
    |> assign(:surveys, load_referenced_surveys(blocks))
  end

  # Keyed by survey id so the canvas can look one up per block without a
  # query in the render path.
  defp load_referenced_surveys(blocks) do
    blocks
    |> Enum.filter(&(&1.type == :survey))
    |> Enum.map(& &1.content["survey_id"])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Map.new(fn survey_id ->
      case Surveys.get_survey(survey_id) do
        nil ->
          {survey_id, %{survey: nil, question_count: 0}}

        survey ->
          {survey_id, %{survey: survey, question_count: Surveys.question_count(survey)}}
      end
    end)
  end

  defp list_pickable_surveys(socket, search) do
    params =
      if search in [nil, ""],
        do: %{},
        else: %{
          "filters" => %{"0" => %{"field" => "title", "op" => "ilike_and", "value" => search}}
        }

    case Surveys.list_surveys_for_user(socket.assigns.current_user, params) do
      {:ok, {surveys, _meta}} -> surveys
      {:error, _meta} -> []
    end
  end

  defp update_survey_block(socket, block_id, changes) do
    block = Enum.find(socket.assigns.blocks, &(&1.id == block_id))

    if can_edit?(socket) && block && block.type == :survey do
      content = Map.merge(block.content, stringify(changes))

      case Content.update_block(socket.assigns.current_user, block, %{"content" => content}) do
        {:ok, updated} ->
          Phoenix.PubSub.broadcast(
            Athena.PubSub,
            "builder:#{socket.assigns.course.id}",
            :refresh_tree
          )

          {:noreply, assign_blocks(socket, replace_block(socket.assigns.blocks, updated))}

        {:error, _changeset} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to update survey block"))}
      end
    else
      {:noreply, socket}
    end
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)

  # Metrics/engagement thresholds are meant to be configured only by whoever
  # actually understands the methodology, independent of general course-edit
  # rights - drop the sub-form's params server-side too, since the inspector
  # already hides the fields but a crafted request could still send them.
  defp strip_unauthorized_engagement_rule(params, socket) do
    if Identity.can?(socket.assigns.current_user, "engagement.update") do
      params
    else
      Map.delete(params, "engagement_rule")
    end
  end

  @doc false
  defp clear_active_uploads(socket, nil), do: socket

  defp clear_active_uploads(socket, media_type) do
    upload_name =
      case to_string(media_type) do
        "video" -> :video_upload
        "attachment" -> :attachment_upload
        _ -> :image_upload
      end

    Enum.reduce(socket.assigns.uploads[upload_name].entries, socket, fn entry, acc ->
      cancel_upload(acc, upload_name, entry.ref)
    end)
  end

  defp find_section(_, nil), do: nil

  defp find_section(sections, id) do
    Enum.find_value(sections, fn section ->
      if section.id == id do
        section
      else
        find_section(section.children || [], id)
      end
    end)
  end

  defp build_breadcrumbs(_sections, nil), do: []

  defp build_breadcrumbs(sections, current_section) do
    path_ids =
      current_section.path.labels
      |> Enum.map(&String.replace(&1, "_", "-"))

    path_ids
    |> Enum.map(fn id -> find_section(sections, id) end)
    |> Enum.reject(&is_nil/1)
  end

  defp parse_raw_list(raw) when is_map(raw) do
    raw
    |> Enum.sort_by(fn {k, _} -> String.to_integer(k) end)
    |> Enum.map(fn {_, v} -> v end)
  end

  defp parse_raw_list(raw) when is_list(raw), do: raw
  defp parse_raw_list(_), do: []

  defp deep_merge(left, right) when is_map(left) and is_map(right) do
    Map.merge(left, right, fn _key, val1, val2 ->
      if is_map(val1) and is_map(val2) do
        deep_merge(val1, val2)
      else
        val2
      end
    end)
  end

  defp deep_merge(_left, right), do: right
end
