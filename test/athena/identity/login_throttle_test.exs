defmodule Athena.Identity.LoginThrottleTest do
  use ExUnit.Case, async: true

  alias Athena.Identity.LoginThrottle

  test "increases the delay up to a minute and rejected attempts do not extend it" do
    login = Ecto.UUID.generate()
    ip = {192, 0, 2, 10}
    now = System.monotonic_time(:millisecond)

    assert :ok = LoginThrottle.reserve(login, ip, now)
    assert :ok = LoginThrottle.reserve(login, ip, now)

    Enum.reduce([2, 5, 15, 30, 60, 60], now, fn delay, now ->
      assert :ok = LoginThrottle.reserve(login, ip, now)
      assert {:error, {:rate_limited, ^delay}} = LoginThrottle.reserve(login, ip, now)

      assert {:error, {:rate_limited, 1}} =
               LoginThrottle.reserve(login, ip, now + delay * 1000 - 1)

      now + delay * 1000
    end)
  end

  test "reserves the first three attempts atomically under concurrent requests" do
    login = Ecto.UUID.generate()
    ip = {192, 0, 2, 11}
    now = System.monotonic_time(:millisecond)

    results =
      1..16
      |> Task.async_stream(fn _ -> LoginThrottle.reserve(login, ip, now) end, max_concurrency: 16)
      |> Enum.frequencies()

    assert results == %{{:ok, :ok} => 3, {:ok, {:error, {:rate_limited, 2}}} => 13}
  end

  test "limits attempts at the same login from different IPs" do
    login = Ecto.UUID.generate()
    now = System.monotonic_time(:millisecond)

    for host <- 1..12 do
      assert :ok = LoginThrottle.reserve(login, {198, 51, 100, host}, now)
    end

    ip = {198, 51, 100, 13}
    assert {:error, {:rate_limited, 60}} = LoginThrottle.reserve(login, ip, now)
    assert :ok = LoginThrottle.reserve(login, ip, now + 60_000)
  end

  test "limits attempts from one IP across different logins" do
    ip = {192, 0, 2, 12}
    now = System.monotonic_time(:millisecond)

    for _ <- 1..300 do
      assert :ok = LoginThrottle.reserve(Ecto.UUID.generate(), ip, now)
    end

    login = Ecto.UUID.generate()
    assert {:error, {:rate_limited, 60}} = LoginThrottle.reserve(login, ip, now)
    assert :ok = LoginThrottle.reserve(login, ip, now + 60_000)
  end
end
