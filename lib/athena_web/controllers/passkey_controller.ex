defmodule AthenaWeb.PasskeyController do
  use AthenaWeb, :controller

  alias Athena.Identity
  alias AthenaWeb.{LoginClientIP, PasskeyOrigin, SessionController}

  plug :require_passkey_origin

  def index(conn, _params) do
    case manager(conn) do
      {:ok, account} ->
        render(conn, :index,
          passkeys: Identity.list_passkeys(account),
          form: Phoenix.Component.to_form(%{}, as: :passkey),
          origin: conn.assigns.passkey_config.origin
        )

      _ ->
        redirect(conn, to: ~p"/me")
    end
  end

  def registration_options(conn, %{"password" => password, "name" => name})
      when is_binary(password) and is_binary(name) and byte_size(name) <= 320 do
    {conn, browser} = browser_session(conn)

    with {:ok, account} <- manager(conn),
         {:ok, options} <-
           Identity.start_passkey_registration(
             account,
             password,
             name,
             browser,
             LoginClientIP.resolve(conn),
             conn.assigns.passkey_config
           ) do
      json(conn, options)
    else
      error -> respond_error(conn, error)
    end
  end

  def registration_options(conn, _params), do: respond_error(conn, :invalid_passkey)

  def register(conn, params) do
    with {:ok, account} <- manager(conn),
         {:ok, _passkey_id} <-
           Identity.finish_passkey_registration(
             account,
             get_session(conn, :passkey_browser),
             params
           ) do
      conn
      |> put_flash(:info, gettext("Passkey registered."))
      |> json(%{redirect_to: ~p"/me/passkeys"})
    else
      error -> respond_error(conn, error)
    end
  end

  def revoke(conn, %{"id" => id}) do
    with {:ok, account} <- manager(conn),
         :ok <- Identity.revoke_passkey(account, id) do
      conn
      |> put_flash(:info, gettext("Passkey revoked."))
      |> redirect(to: ~p"/me/passkeys")
    else
      _ -> send_resp(conn, :not_found, "")
    end
  end

  def login_options(%{assigns: %{current_user: nil}} = conn, _params) do
    {conn, browser} = browser_session(conn)

    case Identity.start_passkey_login(
           browser,
           LoginClientIP.resolve(conn),
           conn.assigns.passkey_config
         ) do
      {:ok, options} -> json(conn, options)
      error -> respond_error(conn, error)
    end
  end

  def login_options(conn, _params), do: respond_error(conn, :invalid_passkey)

  def login(%{assigns: %{current_user: nil}} = conn, params) do
    case Identity.finish_passkey_login(
           get_session(conn, :passkey_browser),
           LoginClientIP.resolve(conn),
           params
         ) do
      {:ok, account} ->
        {conn, return_to} = SessionController.establish_session(conn, account)

        conn
        |> put_flash(:info, gettext("Successfully logged in!"))
        |> json(%{redirect_to: return_to})

      error ->
        respond_error(conn, error)
    end
  end

  def login(conn, _params), do: respond_error(conn, :invalid_passkey)

  defp require_passkey_origin(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case PasskeyOrigin.authorize(conn) do
      {:ok, config} -> assign(conn, :passkey_config, config)
      :error -> conn |> send_resp(:not_found, "") |> halt()
    end
  end

  defp manager(%{
         assigns: %{current_user: %{status: :active, must_change_password: false} = account}
       }),
       do: {:ok, account}

  defp manager(_conn), do: {:error, :forbidden}

  defp browser_session(conn) do
    case get_session(conn, :passkey_browser) do
      nil ->
        browser = :crypto.strong_rand_bytes(32)
        {put_session(conn, :passkey_browser, browser), browser}

      browser ->
        {conn, browser}
    end
  end

  defp respond_error(conn, {:error, {:rate_limited, seconds}}) do
    conn
    |> put_status(:too_many_requests)
    |> put_resp_header("retry-after", Integer.to_string(seconds))
    |> json(%{
      error: gettext("Too many login attempts. Try again in %{seconds} s.", seconds: seconds)
    })
  end

  defp respond_error(conn, _error) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{error: gettext("Passkey verification failed.")})
  end
end
