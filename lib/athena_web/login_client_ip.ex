defmodule AthenaWeb.LoginClientIP do
  @moduledoc false

  import Plug.Conn, only: [get_req_header: 2]

  @spec resolve(Plug.Conn.t()) :: :inet.ip_address()
  def resolve(conn), do: resolve(conn, Application.get_env(:athena, :login_trusted_proxies, []))

  def trusted_proxy?(conn) do
    proxies = Application.get_env(:athena, :login_trusted_proxies, [])
    normalize(conn.remote_ip) in Enum.map(proxies, &normalize/1)
  end

  @spec resolve(Plug.Conn.t(), [:inet.ip_address()]) :: :inet.ip_address()
  def resolve(conn, trusted_proxies) do
    peer = normalize(conn.remote_ip)
    trusted_proxies = Enum.map(trusted_proxies, &normalize/1)

    if peer in trusted_proxies do
      conn
      |> get_req_header("x-forwarded-for")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.reverse()
      |> first_untrusted(trusted_proxies, peer)
    else
      peer
    end
  end

  defp first_untrusted([], _trusted_proxies, peer), do: peer

  defp first_untrusted([value | rest], trusted_proxies, peer) do
    case :inet.parse_address(String.to_charlist(String.trim(value))) do
      {:ok, address} ->
        address = normalize(address)

        if address in trusted_proxies,
          do: first_untrusted(rest, trusted_proxies, peer),
          else: address

      {:error, _reason} ->
        peer
    end
  end

  defp normalize({0, 0, 0, 0, 0, 65_535, high, low}) do
    {div(high, 256), rem(high, 256), div(low, 256), rem(low, 256)}
  end

  defp normalize(address), do: address
end
