defmodule AthenaWeb.TeachingLive.CourseFilterComponent do
  @moduledoc """
  Title search for the course or competition filter on group lists.
  """
  use AthenaWeb, :live_component

  alias Athena.Content

  @doc "Resolves a URL selection within the same access and type scope as the search."
  def selected_course(user, id, type) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, %{type: ^type} = course} <- Content.get_course(user, id) do
      course
    else
      _ -> nil
    end
  end

  @impl true
  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> assign(query: "", results: [])}
  end

  @impl true
  def handle_event("search_courses", %{"query" => query}, socket) do
    term = String.trim(query)

    results =
      if String.length(term) >= 2 do
        Content.search_courses_by_title(socket.assigns.current_user, term,
          type: socket.assigns.course_type
        )
      else
        []
      end

    {:noreply, assign(socket, query: query, results: results)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="relative max-w-sm">
      <%= if @selected_course do %>
        <div class="flex items-center justify-between gap-2 rounded-sm border border-base-300 p-2">
          <span class="truncate font-medium">{@selected_course.title}</span>
          <.icon_button
            id={"#{@id}-clear"}
            patch={@path_fn.(nil)}
            icon="hero-x-mark"
            label={gettext("Clear")}
          />
        </div>
      <% else %>
        <.form
          for={%{}}
          id={"#{@id}-search"}
          phx-target={@myself}
          phx-change="search_courses"
          phx-submit="search_courses"
        >
          <.input
            id={"#{@id}-query"}
            type="search"
            name="query"
            value={@query}
            label={
              if @course_type == :competition,
                do: gettext("Search Competition by Title"),
                else: gettext("Search Course by Title")
            }
            placeholder={gettext("Type at least 2 characters...")}
            phx-debounce="300"
            autocomplete="off"
          />
        </.form>

        <ul
          :if={@results != []}
          id={"#{@id}-results"}
          class="absolute z-20 max-h-60 w-full overflow-y-auto rounded-sm border border-base-300 bg-base-100 shadow"
        >
          <li :for={course <- @results}>
            <.link
              patch={@path_fn.(course.id)}
              class="block px-3 py-2 hover:bg-primary/10 focus-visible:bg-primary/10"
            >
              {course.title}
            </.link>
          </li>
        </ul>
      <% end %>
    </div>
    """
  end
end
