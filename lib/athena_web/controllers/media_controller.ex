defmodule AthenaWeb.MediaController do
  @moduledoc "Authorizes media downloads before redirecting to a short-lived signed URL."
  use AthenaWeb, :controller

  alias Athena.Media

  def download(conn, %{"path" => path_list}) do
    with %{status: :active} = user <- conn.assigns.current_user,
         {:ok, url} <- Media.download_url(user, Enum.join(path_list, "/")) do
      redirect(conn, external: url)
    else
      _ -> conn |> put_status(:forbidden) |> text("Forbidden")
    end
  end
end
