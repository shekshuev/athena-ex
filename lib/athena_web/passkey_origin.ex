defmodule AthenaWeb.PasskeyOrigin do
  @moduledoc false

  import Plug.Conn, only: [get_req_header: 2]
  alias AthenaWeb.LoginClientIP

  def live_session(conn) do
    case authorize(conn) do
      {:ok, config} -> %{"passkey_origin" => config.origin}
      :error -> %{}
    end
  end

  def authorize(conn) do
    with [_ | _] = settings <- Application.get_env(:athena, :passkey, []),
         config = Map.new(settings),
         true <- https_request?(conn),
         true <- matching_authority?(conn, config),
         true <- conn.method == "GET" or get_req_header(conn, "origin") == [config.origin] do
      {:ok, config}
    else
      _ -> :error
    end
  end

  defp https_request?(conn) do
    case get_req_header(conn, "x-forwarded-proto") do
      ["https"] -> LoginClientIP.trusted_proxy?(conn)
      [] -> conn.scheme == :https
      _ -> false
    end
  end

  defp matching_authority?(conn, config) do
    authority = config.rp_id <> if(config.port == 443, do: "", else: ":#{config.port}")

    case get_req_header(conn, "host") do
      [host] when config.port == 443 -> host in [authority, authority <> ":443"]
      [host] -> host == authority
      [] -> conn.host == config.rp_id and conn.port == config.port
      _ -> false
    end
  end
end
