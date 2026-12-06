defmodule AthenaWeb.LoginClientIPTest do
  use ExUnit.Case, async: true

  import Plug.Conn, only: [put_req_header: 3]
  alias AthenaWeb.LoginClientIP

  test "ignores the forwarded header from a direct or untrusted connection" do
    conn =
      :get
      |> Plug.Test.conn("/")
      |> Map.put(:remote_ip, {192, 0, 2, 1})
      |> put_req_header("x-forwarded-for", "198.51.100.1")

    assert LoginClientIP.resolve(conn, [{127, 0, 0, 1}]) == {192, 0, 2, 1}
  end

  test "skips trusted proxies from the downstream end of the forwarded chain" do
    conn =
      :get
      |> Plug.Test.conn("/")
      |> Map.put(:remote_ip, {0, 0, 0, 0, 0, 65_535, 32_512, 1})
      |> put_req_header("x-forwarded-for", "198.51.100.1, 192.0.2.1, 10.0.0.1")

    assert LoginClientIP.resolve(conn, [{127, 0, 0, 1}, {10, 0, 0, 1}]) == {192, 0, 2, 1}
  end
end
