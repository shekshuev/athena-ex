defmodule AthenaWeb.SessionController do
  @moduledoc """
  Handles user authentication sessions.

  Responsible for creating the session cookie upon successful login
  (verifying both login and password) and clearing it upon logout.
  """

  use AthenaWeb, :controller
  alias Athena.Identity
  alias Athena.Audit
  alias AthenaWeb.LoginClientIP

  @doc """
  Creates a new session for the user if credentials are valid.
  """
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def create(conn, %{"user" => %{"login" => login, "password" => password}})
      when is_binary(login) and is_binary(password) do
    remote_ip = LoginClientIP.resolve(conn)

    case Identity.authenticate(login, password, remote_ip) do
      {:ok, account} ->
        {conn, return_to} = establish_session(conn, account)

        conn
        |> put_flash(:info, gettext("Successfully logged in!"))
        |> redirect(to: return_to)

      {:error, :account_blocked} ->
        conn
        |> put_flash(
          :error,
          gettext("Your account is blocked. Try again later or contact admin.")
        )
        |> redirect(to: "/auth/login")

      {:error, :invalid_credentials} ->
        conn
        |> put_flash(:error, gettext("Authentication failed."))
        |> redirect(to: "/auth/login")

      {:error, {:rate_limited, seconds}} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(seconds))
        |> put_flash(
          :error,
          gettext("Too many login attempts. Try again in %{seconds} s.", seconds: seconds)
        )
        |> redirect(to: "/auth/login")
    end
  end

  def create(conn, _params) do
    conn
    |> put_flash(:error, gettext("Authentication failed."))
    |> redirect(to: "/auth/login")
  end

  @doc "Creates a browser session for an account whose credentials were verified."
  def establish_session(conn, account) do
    return_to = get_session(conn, :permalink_return_to) || "/dashboard"

    conn =
      if account.must_change_password,
        do: conn,
        else: delete_session(conn, :permalink_return_to)

    conn =
      conn
      |> configure_session(renew: true)
      |> put_session(:account_id, account.id)
      |> put_session(:account_session_version, account.session_version)
      |> delete_session(:password_reset_token)
      |> delete_session(:passkey_browser)

    {conn, return_to}
  end

  @doc """
  Deletes the current user session (logout).
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def delete(conn, _params) do
    Audit.event("auth.logged_out", account_id: get_session(conn, :account_id))

    conn
    |> clear_session()
    |> put_flash(:info, gettext("Logged out successfully."))
    |> redirect(to: "/")
  end
end
