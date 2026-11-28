defmodule AthenaWeb.StudioLive.LibraryEditor do
  @moduledoc """
  Standalone editor for Library Blocks.
  Uses a strict two-column card UI, matching GradingDetail.
  Implements strict RBAC, real-time collaboration updates, and full block features.
  """
  use AthenaWeb, :live_view

  alias Athena.Content
  alias Athena.Content.LibraryBlock
  alias Athena.Execution
  alias Athena.Identity
  alias Athena.Learning
  import AthenaWeb.BlockComponents

  on_mount {AthenaWeb.Hooks.Permission, "library.read"}

  @return_query_keys ~w(search type tag pinned_only page page_size order_by order_directions)

  @impl true
  def mount(params, _session, socket) do
    course_bank_mode = socket.assigns.live_action == :course_library

    {course_id, block_id} =
      if course_bank_mode do
        {params["id"], params["block_id"]}
      else
        {nil, params["id"]}
      end

    # The library list forwards its filters/pagination so "back" lands on the same page.
    return_query = Map.take(params, @return_query_keys)

    return_path =
      if course_bank_mode do
        ~p"/studio/courses/#{course_id}/library?#{return_query}"
      else
        ~p"/studio/library?#{return_query}"
      end

    with :ok <- authorize_course(socket.assigns.current_user, course_id),
         {:ok, block} <- Content.get_library_block(socket.assigns.current_user, block_id),
         role when role != :none <- determine_role(block, socket.assigns.current_user) do
      if connected?(socket) do
        Phoenix.PubSub.subscribe(Athena.PubSub, "library_access")
        Phoenix.PubSub.subscribe(Athena.PubSub, "user_library:#{socket.assigns.current_user.id}")
        Phoenix.PubSub.subscribe(Athena.PubSub, "public_library")
      end

      form = to_form(LibraryBlock.changeset(block, %{}))

      {:ok,
       socket
       |> assign(
         role: role,
         page_title:
           if(role in [:owner, :writer],
             do: gettext("Edit Template"),
             else: gettext("View Template")
           ),
         block: block,
         form: form,
         course_bank_mode: course_bank_mode,
         course_id: course_id,
         return_path: return_path,
         return_query: return_query,
         tags_string: Enum.join(block.tags || [], ", "),
         show_media_modal: false,
         upload_type: nil,
         pending_uploads: %{},
         running_tests: %{},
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
         |> put_flash(:error, gettext("Template not found or access denied."))
         |> push_navigate(to: return_path)}
    end
  end

  @doc """
  Best-effort cleanup if the editor goes away (tab closed, crash, navigation)
  while a test run is still open – see `AthenaWeb.StudioLive.Builder.terminate/2`;
  `Athena.Learning.Workers.TestRunCleanup` is the real backstop.
  """
  @impl true
  def terminate(_reason, socket) do
    if session = socket.assigns[:test_run_session] do
      Learning.cleanup_test_run(session)
    end

    :ok
  end

  # Sent by the nested `Player`/exam LiveViews of the test run – see the same
  # handlers in `AthenaWeb.StudioLive.Builder` for why they message the parent
  # instead of navigating.
  @impl true
  def handle_info({:test_run_enter_exam, block_id, block_type}, socket) do
    {:noreply,
     assign(socket, :test_run_active_exam, %{block_id: block_id, block_type: block_type})}
  end

  @impl true
  def handle_info({:test_run_exam_finished, flash_type, msg}, socket) do
    {:noreply,
     socket
     |> assign(:test_run_active_exam, nil)
     |> put_flash(flash_type, msg)}
  end

  @impl true
  def handle_info(:refresh_library, socket) do
    with :ok <- authorize_course(socket.assigns.current_user, socket.assigns.course_id),
         {:ok, block} <-
           Content.get_library_block(socket.assigns.current_user, socket.assigns.block.id),
         new_role when new_role != :none <- determine_role(block, socket.assigns.current_user) do
      socket =
        if new_role != socket.assigns.role do
          put_flash(socket, :info, gettext("Your access level has been updated."))
        else
          socket
        end

      {:noreply, assign(socket, block: block, role: new_role)}
    else
      :none ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Your access to this template was revoked."))
         |> push_navigate(to: socket.assigns.return_path)}

      _ ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("This template is no longer available."))
         |> push_navigate(to: socket.assigns.return_path)}
    end
  end

  @impl true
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
        {AthenaWeb.StudioLive.MediaUploadComponent, {:saved, _block_id, media_type, results}},
        socket
      ) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})

        successful_results =
          results
          |> Enum.filter(&match?({:ok, _}, &1))
          |> Enum.map(fn {:ok, map} -> map end)

        case media_type do
          "tiptap_image" ->
            {:noreply, handle_tiptap_image_upload(socket, block.id, successful_results)}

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

      _ ->
        {:noreply, socket}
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

  @impl true
  def handle_event("copy_block", _params, socket) do
    user = socket.assigns.current_user
    block = socket.assigns.block

    with true <- Identity.can?(user, "library.create"),
         {:ok, copy} <- duplicate_block(socket, block) do
      new_path =
        if socket.assigns.course_bank_mode do
          ~p"/studio/courses/#{socket.assigns.course_id}/library/#{copy.id}/editor?#{socket.assigns.return_query}"
        else
          ~p"/studio/library/#{copy.id}/editor?#{socket.assigns.return_query}"
        end

      {:noreply,
       socket
       |> put_flash(:info, gettext("Template duplicated successfully"))
       |> push_navigate(to: new_path)}
    else
      _ ->
        {:noreply, put_flash(socket, :error, gettext("Failed to duplicate template"))}
    end
  end

  def handle_event("update_content", %{"content" => parsed}, socket) do
    if can_edit?(socket) do
      block = socket.assigns.block
      new_content = build_updated_content(block, parsed)

      update_and_assign(socket, block, %{"content" => new_content})
    else
      {:noreply, socket}
    end
  end

  def handle_event("add_quiz_option", _, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        options = parse_raw_list(Map.get(content_map, "options", []))

        new_option = %{
          "id" => Ecto.UUID.generate(),
          "text" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "is_correct" => false,
          "explanation" => ""
        }

        new_content = Map.put(content_map, "options", options ++ [new_option])
        update_and_assign(socket, block, %{"content" => new_content})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove_quiz_option", %{"option_id" => option_id}, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        options = Map.get(content_map, "options", []) |> Enum.reject(&(&1["id"] == option_id))

        update_and_assign(socket, block, %{"content" => Map.put(content_map, "options", options)})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("add_quiz_pair", _, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        pairs = parse_raw_list(Map.get(content_map, "pairs", []))

        new_pair = %{
          "id" => Ecto.UUID.generate(),
          "left" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]},
          "right" => %{"type" => "doc", "content" => [%{"type" => "paragraph"}]}
        }

        new_content = Map.put(content_map, "pairs", pairs ++ [new_pair])
        update_and_assign(socket, block, %{"content" => new_content})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove_quiz_pair", %{"pair_id" => pair_id}, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        pairs = Map.get(content_map, "pairs", []) |> Enum.reject(&(&1["id"] == pair_id))

        update_and_assign(socket, block, %{"content" => Map.put(content_map, "pairs", pairs)})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("add_ticket_slot", _, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        slots = parse_raw_list(Map.get(content_map, "slots", []))

        new_slot = %{
          "id" => Ecto.UUID.generate(),
          "tags" => []
        }

        new_content = Map.put(content_map, "slots", slots ++ [new_slot])
        update_and_assign(socket, block, %{"content" => new_content})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove_ticket_slot", %{"slot_id" => slot_id}, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        slots = Map.get(content_map, "slots", []) |> Enum.reject(&(&1["id"] == slot_id))

        update_and_assign(socket, block, %{"content" => Map.put(content_map, "slots", slots)})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("add_quiz_slot", _, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        slots = parse_raw_list(Map.get(content_map, "slots", []))

        new_slot = %{
          "id" => Ecto.UUID.generate(),
          "tags" => [],
          "count" => 1
        }

        new_content = Map.put(content_map, "slots", slots ++ [new_slot])
        update_and_assign(socket, block, %{"content" => new_content})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove_quiz_slot", %{"slot_id" => slot_id}, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        slots = Map.get(content_map, "slots", []) |> Enum.reject(&(&1["id"] == slot_id))

        update_and_assign(socket, block, %{"content" => Map.put(content_map, "slots", slots)})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("update_quiz_content", params, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})

        content_map =
          if ans = params["correct_answer"],
            do: Map.put(content_map, "correct_answer", ans),
            else: content_map

        content_map =
          if opts = params["options"],
            do:
              Map.put(
                content_map,
                "options",
                parse_quiz_options(opts, params["correct_option_id"])
              ),
            else: content_map

        content_map =
          if pairs = params["pairs"],
            do: Map.put(content_map, "pairs", parse_quiz_pairs(pairs)),
            else: content_map

        update_and_assign(socket, block, %{"content" => content_map})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("delete_attachment", %{"url" => url}, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        content_map = normalize_content(block.content || %{})
        files = Map.get(content_map, "files", []) |> Enum.reject(&(&1["url"] == url))

        update_and_assign(socket, block, %{"content" => Map.put(content_map, "files", files)})

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("request_media_upload", %{"media_type" => type}, socket) do
    case can_edit?(socket) do
      true -> {:noreply, assign(socket, show_media_modal: true, upload_type: type)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_media_upload", _, socket) do
    case can_edit?(socket) do
      true -> {:noreply, assign(socket, show_media_modal: false, upload_type: nil)}
      _ -> {:noreply, socket}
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
      unique_id = Ecto.UUID.generate()
      clean_name = file_name |> String.replace(~r/[^a-zA-Z0-9_\-\.]/, "_")
      key = "library/#{socket.assigns.current_user.id}/#{unique_id}-#{clean_name}"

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
         block_id: socket.assigns.block.id,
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

  def handle_event("add_test_case", _, socket) do
    if can_edit?(socket) do
      block = socket.assigns.block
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
      update_and_assign(socket, block, %{"content" => new_content})
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove_test_case", %{"tc_id" => tc_id}, socket) do
    if can_edit?(socket) do
      block = socket.assigns.block
      content_map = normalize_content(block.content || %{})
      test_cases = parse_raw_list(Map.get(content_map, "test_cases", []))

      new_tc_list = Enum.reject(test_cases, fn tc -> Map.get(tc, "id") == tc_id end)
      new_content = Map.put(content_map, "test_cases", new_tc_list)

      update_and_assign(socket, block, %{"content" => new_content})
    else
      {:noreply, socket}
    end
  end

  def handle_event("start_test_run", _, socket) do
    if socket.assigns.test_run_session do
      {:noreply, socket}
    else
      case Learning.start_library_block_test_run(
             socket.assigns.current_user,
             socket.assigns.block.id,
             course_id: socket.assigns.course_id
           ) do
        {:ok, test_run_session} ->
          {:noreply, assign(socket, test_run_session: test_run_session)}

        {:error, _reason} ->
          {:noreply,
           put_flash(socket, :error, gettext("Could not start a test run for this template."))}
      end
    end
  end

  def handle_event("close_test_run", _, socket) do
    if session = socket.assigns[:test_run_session] do
      Learning.cleanup_test_run(session)
    end

    {:noreply, assign(socket, test_run_session: nil, test_run_active_exam: nil)}
  end

  def handle_event("select_multicode_language", %{"language" => language}, socket) do
    block = socket.assigns.block

    with true <- can_edit?(socket) and block.type == :multicode,
         true <- language in Enum.map(Execution.options(), &elem(&1, 1)) and language != "sql",
         content =
           block.content
           |> Content.multicode_editor_content()
           |> Map.drop(~w(initial_code solution_code time_limit memory_limit))
           |> Map.put("active_language", language)
           |> Map.update("languages", %{language => %{}}, &Map.put_new(&1, language, %{})),
         {:ok, updated} <-
           Content.update_library_block(socket.assigns.current_user, block, %{
             "content" => content
           }) do
      {:noreply, assign(socket, :block, updated)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("run_instructor_test", _, socket) do
    if can_edit?(socket) do
      block = Content.multicode_project(socket.assigns.block, nil, true)
      content_map = normalize_content(block.content || %{})

      if content_map["language"] == "sql" do
        code = content_map["solution_code"] || ""
        dispatch_sql_test_run(socket, block, code, content_map)
      else
        code = content_map["solution_code"] || ""
        test_cases = content_map["test_cases"] || []
        dispatch_test_run(socket, block, code, test_cases)
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("update_meta", %{"library_block" => params} = form_data, socket) do
    case can_edit?(socket) do
      true ->
        block = socket.assigns.block
        tags_string = Map.get(form_data, "tags_string", socket.assigns.tags_string)

        params =
          if Map.has_key?(form_data, "tags_string") do
            tags =
              tags_string
              |> String.split(",", trim: true)
              |> Enum.map(&String.trim/1)
              |> Enum.reject(&(&1 == ""))

            Map.put(params, "tags", tags)
          else
            params
          end

        content_map = normalize_content(block.content || %{})
        content_overrides = Map.get(params, "content", %{})

        content_overrides =
          content_map
          |> apply_quiz_meta_overrides(content_overrides)
          |> apply_exam_meta_overrides(block.type, form_data)

        final_content = deep_merge(content_map, content_overrides)
        final_params = Map.put(params, "content", final_content)

        case Content.update_library_block(socket.assigns.current_user, block, final_params) do
          {:ok, updated_block} ->
            {:noreply,
             assign(socket,
               block: updated_block,
               form: to_form(LibraryBlock.changeset(updated_block, %{})),
               tags_string: tags_string
             )}

          {:error, :forbidden} ->
            {:noreply,
             put_flash(socket, :error, gettext("Your access to this template was revoked."))}

          {:error, changeset} ->
            changeset = %{changeset | action: :update}
            err_msg = format_changeset_errors(changeset)

            {:noreply,
             socket
             |> put_flash(:error, gettext("Validation error: %{err}", err: err_msg))
             |> assign(form: to_form(changeset))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("update_block_meta", %{"block" => block_params} = params, socket) do
    id = block_params["id"]

    if can_edit?(socket) and socket.assigns.block.id == id do
      block = socket.assigns.block
      content_map = normalize_content(block.content || %{})
      content_overrides = Map.get(block_params, "content", %{})

      content_overrides =
        content_map
        |> apply_quiz_meta_overrides(content_overrides)
        |> apply_exam_meta_overrides(block.type, params)

      new_content = deep_merge(content_map, content_overrides)
      final_params = Map.put(block_params, "content", new_content)

      update_and_assign(socket, block, final_params)
    else
      {:noreply, socket}
    end
  end

  defp build_updated_content(%{type: :attachment} = block, parsed) do
    block.content |> normalize_content() |> Map.put("description", parsed)
  end

  defp build_updated_content(%{type: :quiz_question} = block, parsed) do
    block.content |> normalize_content() |> Map.put("body", parsed)
  end

  defp build_updated_content(%{type: :file_assignment} = block, parsed) do
    block.content |> normalize_content() |> Map.put("body", parsed)
  end

  defp build_updated_content(%{type: type} = block, parsed) when type in [:code, :multicode] do
    block.content |> normalize_content() |> Map.put("body", parsed)
  end

  defp build_updated_content(_block, parsed), do: parsed

  defp dispatch_sql_test_run(socket, block, code, content_map) do
    mode = content_map["evaluation_mode"] || "query_result"

    if mode == "query_result" and String.trim(code) == "" do
      {:noreply,
       put_flash(socket, :error, gettext("Please write a Reference Solution SQL first!"))}
    else
      execute_remote_verifier(socket, block, code)
    end
  end

  defp dispatch_test_run(socket, _block, "", _test_cases) do
    {:noreply, put_flash(socket, :error, gettext("Please write a Reference Solution first!"))}
  end

  defp dispatch_test_run(socket, _block, _code, []) do
    {:noreply, put_flash(socket, :warning, gettext("Add at least one Test Case before testing."))}
  end

  defp dispatch_test_run(socket, block, code, _test_cases) do
    execute_remote_verifier(socket, block, code)
  end

  defp execute_remote_verifier(socket, block, code) do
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

  defp update_and_assign(socket, block, params) do
    case Content.update_library_block(socket.assigns.current_user, block, params) do
      {:ok, updated} ->
        {:noreply,
         assign(socket, block: updated, form: to_form(LibraryBlock.changeset(updated, %{})))}

      {:error, :forbidden} ->
        {:noreply,
         put_flash(socket, :error, gettext("Your access to this template was revoked."))}

      {:error, changeset} ->
        changeset = %{changeset | action: :update}
        err_msg = format_changeset_errors(changeset)

        {:noreply,
         socket
         |> put_flash(:error, gettext("Validation error: %{err}", err: err_msg))
         |> assign(form: to_form(changeset))}
    end
  end

  defp handle_tiptap_image_upload(socket, block_id, successful_results) do
    socket = assign(socket, show_media_modal: false, upload_type: nil)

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
    new_content =
      case media_type do
        "attachment" ->
          Map.put(content_map, "files", Map.get(content_map, "files", []) ++ successful_results)

        _ ->
          case List.first(successful_results) do
            nil -> content_map
            file_map -> Map.put(content_map, "url", file_map["url"])
          end
      end

    error_count = length(results) - length(successful_results)

    socket =
      socket
      |> assign(show_media_modal: false, upload_type: nil)

    socket =
      if error_count > 0 do
        put_flash(socket, :error, gettext("Failed to save %{count} file(s)", count: error_count))
      else
        socket
      end

    update_and_assign(socket, block, %{"content" => new_content})
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :multicode, if(assigns.block.type == :multicode, do: assigns.block))
    assigns = assign(assigns, :block, Content.multicode_project(assigns.block, nil, true))

    assigns =
      assign(assigns,
        block_mode: if(assigns.role in [:owner, :writer], do: :edit, else: :preview),
        inherited_edit:
          assigns.role == :writer and
            not Content.library_block_access(assigns.current_user, assigns.block).can_manage,
        can_copy:
          Identity.can?(assigns.current_user, "library.create") and
            can_copy_to_course?(assigns.current_user, assigns.course_id)
      )

    ~H"""
    <%!-- `--sticky-offset` keeps the editor's own sticky toolbar clear of the sticky header --%>
    <div
      class={@course_bank_mode && "fixed inset-0 z-50 bg-base-100 overflow-y-auto p-4 pb-20 sm:p-8"}
      style="--sticky-offset: 3.75rem"
    >
      <%!-- `inert` takes the page out of the selection/Ctrl+A/focus order while the test-run overlay is up, so the editor's own copy of the prompt can't be copied from behind it --%>
      <div inert={@test_run_session != nil}>
        <.page_container size="wide" class={not @course_bank_mode && "pb-20"}>
          <p
            :if={@inherited_edit}
            id="library-inherited-edit-notice"
            class="rounded-lg border border-base-300 bg-base-200 p-3 mb-4 text-sm"
          >
            {gettext(
              "You can edit this template through a shared course. Changes affect the original template in every course that uses it. Sharing, visibility and deletion require separate permissions."
            )}
          </p>
          <.sticky_header id="library-editor-header" class="flex items-center gap-4">
            <.link
              id="library-editor-back"
              navigate={@return_path}
              class="btn btn-ghost btn-sm btn-square rounded-sm hover:bg-base-200"
              title={gettext("Back to Library")}
            >
              <.icon name="hero-arrow-left" class="size-5" />
            </.link>
            <div>
              <h1 class="text-2xl font-black font-display tracking-tight">
                {@block.title}
              </h1>
              <div class="text-xs font-bold text-base-content/50 uppercase tracking-widest mt-1">
                {gettext("Block Type:")} {if @multicode,
                  do: gettext("Multicode"),
                  else: Atom.to_string(@block.type) |> String.replace("_", " ")}
              </div>
            </div>

            <div class="ml-auto flex items-center gap-2">
              <.button
                id="library-editor-test-run"
                type="button"
                phx-click="start_test_run"
                phx-disable-with={gettext("Starting...")}
                class="btn btn-outline btn-sm"
                title={gettext("Play this template as a test student")}
              >
                <.icon name="hero-play-circle" class="size-5" />
                <span class="hidden sm:inline">{gettext("Test run")}</span>
              </.button>
              <.button
                :if={@can_copy}
                id="library-editor-copy"
                type="button"
                phx-click="copy_block"
                class="btn btn-ghost btn-sm"
                title={
                  if @course_bank_mode,
                    do: gettext("Create a copy for this course"),
                    else: gettext("Duplicate Template")
                }
              >
                <.icon name="hero-square-2-stack" class="size-5" />
                <span class="hidden sm:inline">
                  {if @course_bank_mode,
                    do: gettext("Create a copy for this course"),
                    else: gettext("Duplicate")}
                </span>
              </.button>
            </div>
          </.sticky_header>

          <div class="flex flex-col lg:flex-row items-start gap-8">
            <div class="flex-1 w-full min-w-0 lg:min-w-125 space-y-6">
              <div class="p-6 bg-base-100 border border-base-300 rounded-sm">
                <div class="flex items-center justify-between mb-6 pb-4 border-b border-base-300">
                  <h2 class="text-lg font-bold">{gettext("Content Editor")}</h2>
                </div>
                <div class="relative w-full">
                  <.content_block
                    block={@multicode || @block}
                    mode={@block_mode}
                    active={true}
                    characters={@characters}
                  />
                  <.block_editor
                    :if={@role in [:owner, :writer]}
                    block={@multicode || @block}
                    target={nil}
                  />
                </div>
              </div>
            </div>

            <div
              :if={@role in [:owner, :writer]}
              class="w-full lg:w-80 xl:w-100 shrink-0 bg-base-100 rounded-sm border border-base-300 xl:sticky xl:top-16 flex flex-col overflow-hidden"
            >
              <div class="flex items-center justify-between gap-3 px-6 py-5 border-b border-base-300">
                <div>
                  <div class="text-[10px] font-bold text-base-content/50 uppercase tracking-widest mb-0.5">
                    {gettext("Inspector")}
                  </div>
                  <div class="text-sm font-bold capitalize">
                    <%= if @block.type == :quiz_exam do %>
                      {gettext("Assessment Session")}
                    <% else %>
                      {if @multicode,
                        do: gettext("Multicode"),
                        else: Atom.to_string(@block.type) |> String.replace("_", " ")} {gettext(
                        "Template"
                      )}
                    <% end %>
                  </div>
                </div>
              </div>

              <div class="p-6 space-y-6">
                <.form for={@form} id="meta-form" phx-change="update_meta" phx-submit="update_meta">
                  <div class="space-y-4 mb-6">
                    <div class="text-xs font-bold text-base-content/50 uppercase tracking-wider">
                      {gettext("General Settings")}
                    </div>

                    <.input
                      field={@form[:title]}
                      type="text"
                      label={gettext("Template Title")}
                      phx-debounce="500"
                    />

                    <fieldset class="fieldset">
                      <label class="label">
                        <span class="label-text font-bold text-sm">
                          {gettext("Tags (comma separated)")}
                        </span>
                      </label>
                      <input
                        type="text"
                        name="tags_string"
                        value={@tags_string}
                        class="input w-full"
                        phx-debounce="500"
                      />
                    </fieldset>
                  </div>

                  <%= if @block.type in [:quiz_question, :quiz_exam, :ticket_exam, :code, :file_assignment, :image, :video] do %>
                    <div class="divider my-4"></div>

                    <div class="space-y-4 mb-6">
                      <div class="text-xs font-bold text-base-content/50 uppercase tracking-wider">
                        {gettext("Advanced Settings")}
                      </div>

                      <%= if @block.type == :quiz_question do %>
                        <.input
                          type="select"
                          name="library_block[content][question_type]"
                          value={@block.content["question_type"] || "open"}
                          label={gettext("Question Type")}
                          options={[
                            {gettext("Exact Match (CTF / Text)"), "exact_match"},
                            {gettext("Single Choice (Radio)"), "single"},
                            {gettext("Multiple Choice (Checkbox)"), "multiple"},
                            {gettext("Open Question (Essay)"), "open"},
                            {gettext("Matching Pairs"), "matching"}
                          ]}
                        />

                        <.input
                          type="select"
                          name="library_block[content][answer_type]"
                          value={@block.content["answer_type"] || "plain_text"}
                          label={gettext("Answer Input Type")}
                          options={[
                            {gettext("Plain Text"), "plain_text"},
                            {gettext("Rich Text"), "rich_text"}
                          ]}
                          phx-debounce="300"
                        />

                        <.input
                          type="checkbox"
                          name="library_block[content][render_prompt_as_image]"
                          value={@block.content["render_prompt_as_image"]}
                          label={
                            gettext("Render prompt as image (blocks copy/select, drops formatting)")
                          }
                          class="checkbox checkbox-sm checkbox-primary"
                        />

                        <%= if @block.content["question_type"] == "exact_match" do %>
                          <.input
                            type="checkbox"
                            name="library_block[content][case_sensitive]"
                            value={@block.content["case_sensitive"]}
                            label={gettext("Case Sensitive")}
                            class="checkbox checkbox-sm checkbox-primary"
                          />
                        <% end %>

                        <div class="mt-4">
                          <.input
                            type="textarea"
                            name="library_block[content][general_explanation]"
                            value={@block.content["general_explanation"]}
                            label={gettext("General Explanation (shown after submission)")}
                            phx-debounce="500"
                            rows="3"
                          />
                        </div>
                      <% end %>

                      <.input
                        :if={@block.type in [:quiz_exam, :ticket_exam, :code, :file_assignment]}
                        id="library-exam-prompt-image"
                        type="checkbox"
                        name="library_block[content][render_prompt_as_image]"
                        value={@block.content["render_prompt_as_image"]}
                        label={
                          gettext("Render prompt as image (blocks copy/select, drops formatting)")
                        }
                        class="checkbox checkbox-sm checkbox-primary"
                      />

                      <%= if @block.type == :quiz_exam do %>
                        <.input
                          type="number"
                          name="library_block[content][time_limit]"
                          value={@block.content["time_limit"]}
                          label={gettext("Time Limit (min)")}
                          placeholder={gettext("Optional")}
                          min="1"
                          phx-debounce="500"
                        />

                        <div class="flex items-center justify-between mb-2 mt-6">
                          <label class="label p-0">
                            <span class="label-text font-bold text-xs uppercase text-base-content/70">
                              {gettext("Question Slots")}
                            </span>
                          </label>
                          <button
                            type="button"
                            phx-click="add_quiz_slot"
                            class="btn btn-xs btn-ghost text-primary"
                          >
                            <.icon name="hero-plus" class="size-3 mr-1" /> {gettext("Add Slot")}
                          </button>
                        </div>

                        <div class="space-y-3">
                          <% quiz_slots = @block.content["slots"] || [] %>
                          <%= for {slot, index} <- Enum.with_index(quiz_slots) do %>
                            <div class="flex items-center gap-2">
                              <input
                                type="hidden"
                                name={"library_block[content][slots][#{index}][id]"}
                                value={slot["id"]}
                              />
                              <div class="w-20">
                                <.input
                                  type="number"
                                  name={"library_block[content][slots][#{index}][count]"}
                                  value={slot["count"] || 1}
                                  min="1"
                                  phx-debounce="500"
                                />
                              </div>
                              <div class="flex-1">
                                <.input
                                  type="text"
                                  name={"library_block[content][slots][#{index}][tags_string]"}
                                  value={Enum.join(slot["tags"] || [], ", ")}
                                  placeholder={gettext("e.g. elixir, hard")}
                                  phx-debounce="500"
                                />
                              </div>
                              <button
                                type="button"
                                phx-click="remove_quiz_slot"
                                phx-value-slot_id={slot["id"]}
                                class="btn btn-ghost btn-sm btn-square text-error"
                                title={gettext("Remove Slot")}
                              >
                                <.icon name="hero-x-mark" class="size-4" />
                              </button>
                            </div>
                          <% end %>
                          <div :if={quiz_slots == []} class="text-sm italic opacity-50 pb-2">
                            {gettext(
                              "No slots added. Add slots to specify how many questions to pick per tag group."
                            )}
                          </div>
                        </div>

                        <div class="collapse collapse-arrow bg-base-200/50 mt-6">
                          <input type="checkbox" />
                          <div class="collapse-title text-xs font-semibold text-base-content/50 uppercase tracking-wider p-3 min-h-0">
                            {gettext("Legacy Tag Rules (used only when no slots are defined)")}
                          </div>
                          <div class="collapse-content space-y-3">
                            <.input
                              type="number"
                              name="library_block[content][count]"
                              value={@block.content["count"] || 10}
                              label={gettext("Questions")}
                              min="1"
                            />
                            <.input
                              type="text"
                              name="tags_mandatory"
                              value={Enum.join(@block.content["mandatory_tags"] || [], ", ")}
                              label={gettext("Mandatory Tags")}
                              phx-debounce="500"
                            />
                            <.input
                              type="text"
                              name="tags_include"
                              value={Enum.join(@block.content["include_tags"] || [], ", ")}
                              label={gettext("Include Pool")}
                              phx-debounce="500"
                            />
                            <.input
                              type="text"
                              name="tags_exclude"
                              value={Enum.join(@block.content["exclude_tags"] || [], ", ")}
                              label={gettext("Exclude Pool")}
                              phx-debounce="500"
                            />
                          </div>
                        </div>
                      <% end %>

                      <%= if @block.type == :ticket_exam do %>
                        <div class="flex flex-col gap-3">
                          <.input
                            type="number"
                            name="library_block[content][time_limit]"
                            value={@block.content["time_limit"]}
                            label={gettext("Time Limit (min)")}
                            placeholder={gettext("Optional")}
                            min="1"
                            phx-debounce="500"
                          />
                        </div>

                        <div class="flex items-center justify-between mb-2 mt-6">
                          <label class="label p-0">
                            <span class="label-text font-bold text-xs uppercase text-base-content/70">
                              {gettext("Ticket Slots")}
                            </span>
                          </label>
                          <button
                            type="button"
                            phx-click="add_ticket_slot"
                            class="btn btn-xs btn-ghost text-primary"
                          >
                            <.icon name="hero-plus" class="size-3 mr-1" /> {gettext("Add Slot")}
                          </button>
                        </div>

                        <div class="space-y-3">
                          <% slots = @block.content["slots"] || [] %>
                          <%= for {slot, index} <- Enum.with_index(slots) do %>
                            <div class="flex items-center gap-2">
                              <input
                                type="hidden"
                                name={"library_block[content][slots][#{index}][id]"}
                                value={slot["id"]}
                              />
                              <div class="flex-1">
                                <.input
                                  type="text"
                                  name={"library_block[content][slots][#{index}][tags_string]"}
                                  value={Enum.join(slot["tags"] || [], ", ")}
                                  placeholder={gettext("e.g. db, theory")}
                                  phx-debounce="500"
                                />
                              </div>
                              <button
                                type="button"
                                phx-click="remove_ticket_slot"
                                phx-value-slot_id={slot["id"]}
                                class="btn btn-ghost btn-sm btn-square text-error"
                                title={gettext("Remove Slot")}
                              >
                                <.icon name="hero-x-mark" class="size-4" />
                              </button>
                            </div>
                          <% end %>
                          <div :if={slots == []} class="text-sm italic opacity-50 pb-2">
                            {gettext("No slots added. Add slots to specify question tags.")}
                          </div>
                        </div>
                      <% end %>

                      <%= if @block.type == :code do %>
                        <AthenaWeb.BlockComponents.multicode_tabs
                          :if={@multicode}
                          block={@multicode}
                          language={@block.content["language"]}
                          author={true}
                          suffix="library"
                        />
                        <.input
                          :if={!@multicode}
                          type="select"
                          name="library_block[content][language]"
                          value={@block.content["language"] || Execution.default_language()}
                          label={gettext("Language")}
                          options={Execution.options()}
                        />
                        <AthenaWeb.BlockComponents.language_runtime_info
                          language={@block.content["language"] || Execution.default_language()}
                          memory_limit={@block.content["memory_limit"] || 65_536}
                        />

                        <%= if @block.content["language"] == "sql" do %>
                          <.input
                            id={"database-engine-#{@block.id}"}
                            type="select"
                            name="library_block[content][database_engine]"
                            value={@block.content["database_engine"] || "postgresql"}
                            label={gettext("Database Engine")}
                            options={Execution.database_options()}
                          />

                          <.input
                            type="select"
                            name="library_block[content][evaluation_mode]"
                            value={@block.content["evaluation_mode"] || "query_result"}
                            label={gettext("Evaluation Mode")}
                            options={[
                              {gettext("Query Result"), "query_result"},
                              {gettext("State Verification"), "state_verification"}
                            ]}
                          />

                          <.input
                            :if={
                              (@block.content["evaluation_mode"] || "query_result") == "query_result"
                            }
                            type="select"
                            name="library_block[content][result_order]"
                            value={@block.content["result_order"] || "auto"}
                            label={gettext("Row Order Comparison")}
                            options={[
                              {gettext("Auto (strict if the solution has ORDER BY)"), "auto"},
                              {gettext("Strict (rows must match the solution order)"), "strict"},
                              {gettext("Ignore row order"), "ignore"}
                            ]}
                          />

                          <.input
                            type="number"
                            name="library_block[content][time_limit]"
                            value={@block.content["time_limit"] || 2.0}
                            label={gettext("Time Limit (s)")}
                            step="0.1"
                            min="0.1"
                            max="15.0"
                            phx-debounce="500"
                          />
                        <% else %>
                          <div class="grid grid-cols-2 gap-3">
                            <.input
                              type="number"
                              name="library_block[content][time_limit]"
                              value={@block.content["time_limit"] || 1.0}
                              label={gettext("Time Limit (s)")}
                              step="0.1"
                              min="0.1"
                              max="15.0"
                              phx-debounce="500"
                            />
                            <.input
                              type="number"
                              name="library_block[content][memory_limit]"
                              value={@block.content["memory_limit"] || 65_536}
                              label={gettext("Memory (KB)")}
                              step="1024"
                              min="16384"
                              max="524288"
                              phx-debounce="500"
                            />
                          </div>
                        <% end %>
                      <% end %>

                      <%= if @block.type == :file_assignment do %>
                        <.input
                          type="number"
                          name="library_block[content][max_files]"
                          value={@block.content["max_files"] || 1}
                          label={gettext("Max Files Allowed")}
                          min="1"
                          max="20"
                          step="1"
                          phx-debounce="500"
                        />
                        <div class="text-xs text-base-content/50 leading-relaxed -mt-2">
                          {gettext(
                            "Students upload files for manual review. Allowed range: 1–20 files."
                          )}
                        </div>
                      <% end %>

                      <%= if @block.type in [:image, :video] do %>
                        <.button
                          type="button"
                          phx-click="request_media_upload"
                          phx-value-media_type={@block.type}
                          class="btn btn-outline w-full mb-2"
                        >
                          <.icon name="hero-cloud-arrow-up" class="size-4" /> {if @block.content[
                                                                                    "url"
                                                                                  ],
                                                                                  do:
                                                                                    gettext(
                                                                                      "Replace File"
                                                                                    ),
                                                                                  else:
                                                                                    gettext(
                                                                                      "Upload File"
                                                                                    )}
                        </.button>
                        <%= if @block.type == :image do %>
                          <.input
                            type="text"
                            name="library_block[content][alt]"
                            value={@block.content["alt"]}
                            label={gettext("Alt Text")}
                            phx-debounce="500"
                          />
                        <% end %>
                        <%= if @block.type == :video do %>
                          <.input
                            type="text"
                            name="library_block[content][poster_url]"
                            value={@block.content["poster_url"]}
                            label={gettext("Poster URL")}
                            phx-debounce="500"
                          />
                        <% end %>
                      <% end %>
                    </div>
                  <% end %>
                </.form>
              </div>

              <div class="p-6 border-t border-base-300 mt-auto">
                <.link
                  id="library-editor-back-bottom"
                  navigate={@return_path}
                  class="btn btn-primary rounded-sm w-full"
                >
                  <.icon name="hero-check-circle" class="size-5 mr-2" />
                  {gettext("Done & Return")}
                </.link>
              </div>
            </div>
          </div>
        </.page_container>
      </div>

      <%= if @show_media_modal and @role in [:owner, :writer] do %>
        <.live_component
          module={AthenaWeb.StudioLive.MediaUploadComponent}
          id="media-uploader"
          show={true}
          block_id={@block.id}
          current_user={@current_user}
          upload_type={@upload_type}
          context="library"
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
    </div>
    """
  end

  defp can_copy_to_course?(_user, nil), do: true

  defp can_copy_to_course?(user, course_id) do
    case Content.get_course(user, course_id) do
      {:ok, course} -> Content.can_edit_course?(user, course)
      _ -> false
    end
  end

  defp duplicate_block(%{assigns: %{course_bank_mode: true}} = socket, block),
    do:
      Content.duplicate_library_block_for_course(
        socket.assigns.current_user,
        socket.assigns.course_id,
        block.id
      )

  defp duplicate_block(socket, block),
    do: Content.duplicate_library_block(socket.assigns.current_user, block)

  defp determine_role(block, user), do: Content.library_block_access(user, block).role

  defp can_edit?(socket) do
    user = socket.assigns.current_user

    authorize_course(user, socket.assigns.course_id) == :ok and
      Content.can_edit_library_block?(user, socket.assigns.block)
  end

  defp authorize_course(_user, nil), do: :ok

  defp authorize_course(user, course_id) do
    with {:ok, _id} <- Ecto.UUID.cast(course_id),
         {:ok, _course} <- Content.get_course(user, course_id) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp normalize_content(%{__struct__: _} = struct),
    do: struct |> Map.from_struct() |> normalize_content()

  defp normalize_content(%{"languages" => _} = content),
    do: Content.multicode_editor_content(content)

  defp normalize_content(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), normalize_content(v)} end)

  defp normalize_content(list) when is_list(list), do: Enum.map(list, &normalize_content/1)
  defp normalize_content(value), do: value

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

  defp apply_case_sensitive_fix(overrides) do
    if Map.has_key?(overrides, "case_sensitive") do
      Map.put(overrides, "case_sensitive", overrides["case_sensitive"] in ["true", true])
    else
      overrides
    end
  end

  defp apply_exact_match_default(overrides, original) do
    if overrides["question_type"] == "exact_match" and original["correct_answer"] in [nil, ""],
      do: Map.put(overrides, "correct_answer", "flag{...}"),
      else: overrides
  end

  defp apply_single_choice_fix(
         %{"question_type" => "single"} = overrides,
         %{"question_type" => "multiple"} = original
       ) do
    {new_opts, _} =
      Enum.map_reduce(original["options"] || [], false, fn opt, found ->
        if opt["is_correct"] in ["true", true] and not found,
          do: {%{opt | "is_correct" => true}, true},
          else: {%{opt | "is_correct" => false}, found}
      end)

    Map.put(overrides, "options", new_opts)
  end

  defp apply_single_choice_fix(overrides, _), do: overrides

  defp apply_exam_meta_overrides(overrides, :quiz_exam, params) do
    content_params =
      get_in(params, ["library_block", "content"]) ||
        get_in(params, ["block", "content"]) ||
        %{}

    overrides =
      case Map.fetch(content_params, "slots") do
        {:ok, raw_slots} -> Map.put(overrides, "slots", parse_raw_slots(raw_slots))
        :error -> overrides
      end

    overrides
    |> parse_and_put_tags(params, "tags_mandatory", "mandatory_tags")
    |> parse_and_put_tags(params, "tags_include", "include_tags")
    |> parse_and_put_tags(params, "tags_exclude", "exclude_tags")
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
    if Map.has_key?(params, param_key),
      do: Map.put(overrides, content_key, parse_tags(params[param_key])),
      else: overrides
  end

  defp parse_tags(nil), do: []

  defp parse_tags(str),
    do:
      str |> String.split(",", trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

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
end
