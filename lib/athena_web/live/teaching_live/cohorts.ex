defmodule AthenaWeb.TeachingLive.Cohorts do
  @moduledoc """
  LiveView for managing student cohorts.

  Displays a paginated and searchable list of cohorts using Streams for optimal
  DOM diffing. Handles cohort deletion and integrates with `CohortFormComponent`
  for creating and editing groups via a slide-over.
  """
  use AthenaWeb, :live_view

  alias Athena.Learning
  alias Athena.Learning.Cohort
  alias Athena.Identity
  alias AthenaWeb.TeachingLive.CohortFormComponent
  alias AthenaWeb.TeachingLive.CourseFilterComponent
  import AthenaWeb.TeachingLive.InstructorComponents

  on_mount {AthenaWeb.Hooks.Permission, "cohorts.read"}

  @doc """
  Initializes the LiveView, setting up the cohorts stream and default assigns.
  """
  @spec mount(map(), map(), Phoenix.LiveView.Socket.t()) :: {:ok, Phoenix.LiveView.Socket.t()}
  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(cohort_to_delete: nil)
     |> assign(:instructor_options, instructor_options(socket.assigns.current_user))
     |> stream(:cohorts, [])}
  end

  @doc """
  Handles URL parameters for pagination, search, and live actions (:index, :new, :edit).
  """
  @spec handle_params(map(), String.t(), Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  @impl true
  def handle_params(params, _url, socket) do
    search = Map.get(params, "search", "")
    instructor_id = Map.get(params, "instructor_id", "")

    selected_course =
      CourseFilterComponent.selected_course(
        socket.assigns.current_user,
        params["course_id"],
        :standard
      )

    flop_params = Map.put(params, "filters", type_filters(search))

    case Learning.list_cohorts(socket.assigns.current_user, flop_params,
           instructor_id: instructor_id,
           course_id: selected_course && selected_course.id
         ) do
      {:ok, {cohorts, meta}} ->
        socket =
          socket
          |> assign(
            meta: meta,
            search: search,
            instructor_id: instructor_id,
            selected_course: selected_course
          )
          |> stream(:cohorts, cohorts, reset: true)
          |> apply_action(socket.assigns.live_action, params)

        {:noreply, socket}

      {:error, _meta} ->
        {:noreply, push_patch(socket, to: ~p"/teaching/cohorts")}
    end
  end

  # This list is scoped to its own cohort type; without it the academic
  # cohorts and the competition teams show up in each other's list.
  defp type_filters("") do
    %{"0" => %{"field" => "type", "op" => "==", "value" => "academic"}}
  end

  defp type_filters(search) do
    %{
      "0" => %{"field" => "type", "op" => "==", "value" => "academic"},
      "1" => %{"field" => "name", "op" => "ilike_and", "value" => search}
    }
  end

  defp instructor_options(user) do
    user
    |> Learning.list_all_instructors()
    |> Enum.map(&{short_name(&1), &1.id})
    |> Enum.sort_by(fn {label, _id} -> label end)
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: gettext("Cohorts"), cohort: nil)
  end

  defp apply_action(socket, :new, _params) do
    if Identity.can?(socket.assigns.current_user, "cohorts.create") do
      assign(socket, page_title: gettext("Create Cohort"), cohort: %Cohort{})
    else
      socket
      |> put_flash(:error, gettext("You don't have permission to create cohorts."))
      |> push_patch(to: ~p"/teaching/cohorts?#{build_query_params(socket.assigns, %{})}")
    end
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Learning.get_cohort(socket.assigns.current_user, id) do
      {:ok, cohort} ->
        if Identity.can?(socket.assigns.current_user, "cohorts.update", cohort) do
          assign(socket, page_title: gettext("Edit Cohort"), cohort: cohort)
        else
          socket
          |> put_flash(:error, gettext("Permission denied."))
          |> push_patch(to: ~p"/teaching/cohorts?#{build_query_params(socket.assigns, %{})}")
        end

      {:error, _} ->
        socket
        |> put_flash(:error, gettext("Not found."))
        |> push_patch(to: ~p"/teaching/cohorts?#{build_query_params(socket.assigns, %{})}")
    end
  end

  @doc """
  Handles UI events such as searching and cohort deletion confirmations.
  """
  @spec handle_event(String.t(), map(), Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  @impl true
  def handle_event("update_filters", filters, socket) do
    overrides =
      %{
        "search" => Map.get(filters, "search", socket.assigns.search),
        "instructor_id" => Map.get(filters, "instructor_id", socket.assigns.instructor_id),
        "page" => 1
      }

    params = build_query_params(socket.assigns, overrides)
    {:noreply, push_patch(socket, to: ~p"/teaching/cohorts?#{params}")}
  end

  def handle_event("update_page_size", %{"page_size" => size}, socket) do
    params = build_query_params(socket.assigns, %{"page_size" => size, "page" => 1})
    {:noreply, push_patch(socket, to: ~p"/teaching/cohorts?#{params}")}
  end

  def handle_event("delete_click", %{"id" => id}, socket) do
    case Learning.get_cohort(socket.assigns.current_user, id) do
      {:ok, cohort} ->
        if Identity.can?(socket.assigns.current_user, "cohorts.delete", cohort) do
          {:noreply, assign(socket, cohort_to_delete: cohort)}
        else
          {:noreply,
           socket
           |> put_flash(:error, gettext("Permission denied."))
           |> push_patch(to: ~p"/teaching/cohorts?#{build_query_params(socket.assigns, %{})}")}
        end

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, gettext("Cohort not found."))}
    end
  end

  def handle_event("confirm_delete", _, %{assigns: %{cohort_to_delete: cohort}} = socket) do
    case Learning.delete_cohort(socket.assigns.current_user, cohort) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Cohort deleted successfully"))
         |> stream_delete(:cohorts, cohort)
         |> assign(cohort_to_delete: nil)}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, gettext("Failed to delete cohort"))}
    end
  end

  def handle_event("cancel_delete", _, socket) do
    {:noreply, assign(socket, cohort_to_delete: nil)}
  end

  @doc """
  Handles messages from child components, such as a successfully saved cohort.
  """
  @spec handle_info(term(), Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  @impl true
  def handle_info({CohortFormComponent, {:saved, cohort}}, socket) do
    {:ok, reloaded} = Learning.get_cohort(socket.assigns.current_user, cohort.id)
    {:noreply, stream_insert(socket, :cohorts, reloaded)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.page_container size="wide" class="space-y-6">
      <div class="flex justify-between items-center">
        <div>
          <h1 class="text-2xl font-display font-bold text-base-content">{gettext("Cohorts")}</h1>
          <p class="text-base-content/60">
            {gettext("Manage student groups and academic flows.")}
          </p>
        </div>
        <.button
          :if={Identity.can?(@current_user, "cohorts.create")}
          patch={~p"/teaching/cohorts/new?#{build_query_params(assigns, %{})}"}
          class="btn btn-primary"
        >
          <.icon name="hero-plus" class="size-5" />
          {gettext("Add Cohort")}
        </.button>
      </div>

      <.form
        for={nil}
        phx-change="update_filters"
        phx-submit="update_filters"
        class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4"
      >
        <div class="relative">
          <.icon
            name="hero-magnifying-glass"
            class="absolute left-3 top-3.5 size-5 text-base-content/50 z-10"
          />
          <.input
            type="text"
            name="search"
            value={@search}
            placeholder={gettext("Search by name...")}
            class="input input-bordered w-full pl-10"
            phx-debounce="500"
          />
        </div>

        <.input
          :if={@instructor_options != []}
          type="select"
          name="instructor_id"
          value={@instructor_id}
          options={[{gettext("Any instructor"), ""} | @instructor_options]}
          class="select select-bordered w-full"
        />
      </.form>

      <% path_fn = fn overrides -> ~p"/teaching/cohorts?#{build_query_params(assigns, overrides)}" end %>

      <.live_component
        module={CourseFilterComponent}
        id="cohorts-course-filter"
        current_user={@current_user}
        course_type={:standard}
        selected_course={@selected_course}
        path_fn={fn id -> path_fn.(%{"course_id" => id, "page" => 1}) end}
      />

      <.table id="cohorts" rows={@streams.cohorts} meta={@meta} path_fn={path_fn}>
        <:col :let={{_id, cohort}} label={gettext("Name")} sort="name">
          <span class="font-bold text-primary">{cohort.name}</span>
        </:col>
        <:col :let={{_id, cohort}} label={gettext("Instructors")}>
          <div class="flex flex-col gap-1">
            <%= if cohort.instructors == [] do %>
              <span class="text-sm opacity-50 italic">{gettext("No instructors")}</span>
            <% else %>
              <.instructor_chip :for={instructor <- cohort.instructors} instructor={instructor} />
            <% end %>
          </div>
        </:col>
        <:col :let={{_id, cohort}} label={gettext("Created")} sort="inserted_at">
          <span class="text-sm opacity-60">
            {TimeZones.format(cohort.inserted_at, "%d.%m.%Y")}
          </span>
        </:col>
        <:action :let={{_id, cohort}}>
          <div class="flex justify-end gap-2">
            <.icon_button
              navigate={~p"/teaching/cohorts/#{cohort.id}"}
              icon="hero-eye"
              label={gettext("View Details")}
            />

            <.icon_button
              :if={Identity.can?(@current_user, "cohorts.update", cohort)}
              patch={~p"/teaching/cohorts/#{cohort.id}/edit?#{build_query_params(assigns, %{})}"}
              icon="hero-pencil-square"
              label={gettext("Edit")}
            />

            <.icon_button
              :if={Identity.can?(@current_user, "cohorts.delete", cohort)}
              type="button"
              phx-click="delete_click"
              phx-value-id={cohort.id}
              icon="hero-trash"
              label={gettext("Delete")}
              variant="danger"
            />
          </div>
        </:action>
      </.table>

      <.empty_state
        :if={@meta.total_count == 0}
        icon="hero-user-group"
        title={gettext("No cohorts yet")}
        description={gettext("Create one to get started.")}
      />

      <div class="flex justify-end">
        <.pagination meta={@meta} path_fn={path_fn} />
      </div>

      <.slide_over
        id="cohort-slideover"
        show={@live_action in [:new, :edit]}
        title={@page_title}
        on_close={JS.patch(~p"/teaching/cohorts?#{build_query_params(assigns, %{})}")}
      >
        <.live_component
          :if={@cohort}
          module={CohortFormComponent}
          id={@cohort.id || :new}
          action={@live_action}
          cohort={@cohort}
          current_user={@current_user}
          patch={~p"/teaching/cohorts?#{build_query_params(assigns, %{})}"}
        />
      </.slide_over>

      <.modal
        id="delete-cohort-modal"
        show={@cohort_to_delete != nil}
        title={gettext("Delete Cohort")}
        description={
          gettext(
            "Are you sure you want to delete this cohort? All student enrollments associated with this group will also be removed."
          )
        }
        confirm_label={gettext("Delete")}
        danger={true}
        on_cancel={JS.push("cancel_delete")}
        on_confirm={JS.push("confirm_delete")}
      />
    </.page_container>
    """
  end

  @doc false
  defp build_query_params(assigns, overrides) do
    meta = assigns.meta

    order_by =
      meta.flop.order_by
      |> List.wrap()
      |> Enum.map(&to_string/1)

    order_directions =
      meta.flop.order_directions
      |> List.wrap()
      |> Enum.map(&to_string/1)

    %{
      "search" => assigns.search,
      "instructor_id" => assigns.instructor_id,
      "course_id" => assigns.selected_course && assigns.selected_course.id,
      "page" => meta.current_page,
      "page_size" => meta.page_size,
      "order_by" => order_by,
      "order_directions" => order_directions
    }
    |> Map.merge(overrides)
    |> Enum.reject(fn {_, v} -> is_nil(v) or v == "" or v == [] end)
    |> Map.new()
  end
end
