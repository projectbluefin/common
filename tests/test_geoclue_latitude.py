"""Tests for system_files/bluefin/usr/libexec/get-geoclue-latitude.

The helper talks to a fake GeoClue service on a private dbus-daemon, reached
through DBUS_SYSTEM_BUS_ADDRESS. Like real GeoClue (gclue-service-manager.c,
on_peer_vanished), the fake deletes a client as soon as the connection that
created it leaves the bus, so a helper that spreads its calls over several
connections fails here the way it fails on a real system.
"""

import os
import shutil
import subprocess
import sys
import textwrap
import time
from pathlib import Path

import pytest

pytest.importorskip("gi")
if shutil.which("dbus-daemon") is None:
    pytest.skip("dbus-daemon not installed", allow_module_level=True)

ROOT = Path(__file__).resolve().parent.parent
HELPER = ROOT / "system_files/bluefin/usr/libexec/get-geoclue-latitude"

FAKE_GEOCLUE = textwrap.dedent(
    r'''
    import os, sys
    from gi.repository import Gio, GLib

    LAT, LON = float(os.environ["FAKE_LAT"]), float(os.environ["FAKE_LON"])
    MODE = os.environ.get("FAKE_MODE", "ok")
    XML = """
    <node>
      <interface name="org.freedesktop.GeoClue2.Manager">
        <method name="CreateClient"><arg type="o" direction="out"/></method>
      </interface>
      <interface name="org.freedesktop.GeoClue2.Client">
        <method name="Start"/><method name="Stop"/>
        <property name="Location" type="o" access="read"/>
        <property name="DesktopId" type="s" access="readwrite"/>
        <property name="RequestedAccuracyLevel" type="u" access="readwrite"/>
      </interface>
      <interface name="org.freedesktop.GeoClue2.Location">
        <property name="Latitude" type="d" access="read"/>
        <property name="Longitude" type="d" access="read"/>
      </interface>
    </node>"""
    node = Gio.DBusNodeInfo.new_for_xml(XML)
    bus = Gio.DBusConnection.new_for_address_sync(
        os.environ["DBUS_SYSTEM_BUS_ADDRESS"],
        Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
        | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
    clients = {}  # path -> [owner, registration ids, started]
    counter = [0]
    LOC = "/org/freedesktop/GeoClue2/Location/1"

    def deny(inv):
        inv.return_dbus_error("org.freedesktop.DBus.Error.AccessDenied", "denied")

    def drop(path):
        for rid in clients.pop(path)[1]:
            bus.unregister_object(rid)

    def on_vanished(conn, sender, path, iface, signal, params):
        name, old, new = params.unpack()
        if name.startswith(":") and not new:
            for p in [p for p, c in clients.items() if c[0] == name]:
                drop(p)

    bus.signal_subscribe("org.freedesktop.DBus", "org.freedesktop.DBus",
                         "NameOwnerChanged", "/org/freedesktop/DBus", None,
                         Gio.DBusSignalFlags.NONE, on_vanished)

    def client_call(conn, sender, path, iface, method, params, inv):
        if clients.get(path, [None])[0] != sender:
            inv.return_dbus_error("org.freedesktop.DBus.Error.AccessDenied",
                                  "not the owner of this client")
            return
        if method == "Start":
            if MODE == "deny-start":
                return deny(inv)
            clients[path][2] = True
        inv.return_value(None)

    def client_get(conn, sender, path, iface, prop):
        if prop == "Location":
            ready = clients[path][2] and MODE != "never"
            return GLib.Variant("o", LOC if ready else "/")
        return GLib.Variant("s", "") if prop == "DesktopId" else GLib.Variant("u", 0)

    def client_set(conn, sender, path, iface, prop, value):
        return True

    def loc_get(conn, sender, path, iface, prop):
        return GLib.Variant("d", LAT if prop == "Latitude" else LON)

    def manager_call(conn, sender, path, iface, method, params, inv):
        if MODE == "deny-create":
            return deny(inv)
        counter[0] += 1
        cpath = f"/org/freedesktop/GeoClue2/Client/{counter[0]}"
        rid = bus.register_object(cpath, node.lookup_interface(
            "org.freedesktop.GeoClue2.Client"), client_call, client_get, client_set)
        clients[cpath] = [sender, [rid], False]
        inv.return_value(GLib.Variant("(o)", (cpath,)))

    bus.register_object("/org/freedesktop/GeoClue2/Manager", node.lookup_interface(
        "org.freedesktop.GeoClue2.Manager"), manager_call, None, None)
    bus.register_object(LOC, node.lookup_interface(
        "org.freedesktop.GeoClue2.Location"), None, loc_get, None)
    bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus",
                  "org.freedesktop.DBus", "RequestName",
                  GLib.Variant("(su)", ("org.freedesktop.GeoClue2", 4)),
                  None, Gio.DBusCallFlags.NONE, -1, None)
    print("ready", flush=True)
    GLib.MainLoop().run()
    '''
)


@pytest.fixture
def private_bus(tmp_path):
    proc = subprocess.Popen(
        ["dbus-daemon", "--session", "--nofork", "--print-address"],
        stdout=subprocess.PIPE, text=True,
    )
    address = proc.stdout.readline().strip()
    yield address
    proc.terminate()
    proc.wait(timeout=5)


def start_geoclue(address, lat, lon, mode="ok"):
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=address,
               FAKE_LAT=str(lat), FAKE_LON=str(lon), FAKE_MODE=mode)
    proc = subprocess.Popen([sys.executable, "-c", FAKE_GEOCLUE], env=env,
                            stdout=subprocess.PIPE, text=True)
    assert proc.stdout.readline().strip() == "ready"
    return proc


def run_helper(address, helper=HELPER):
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=address)
    return subprocess.run([sys.executable, str(helper)], env=env, check=False,
                          capture_output=True, text=True, timeout=60)


@pytest.fixture
def geoclue(private_bus):
    procs = []

    def start(lat=45.5, lon=10.0, mode="ok"):
        procs.append(start_geoclue(private_bus, lat, lon, mode))
        return private_bus

    yield start
    for p in procs:
        p.terminate()
        p.wait(timeout=5)


@pytest.mark.parametrize("lat,expected", [(45.5, "45.500000"), (-33.9, "-33.900000"), (51.0, "51.000000")])
def test_prints_latitude(geoclue, lat, expected):
    result = run_helper(geoclue(lat=lat))
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == expected


def test_output_matches_the_wallpaper_script_format(geoclue):
    import re
    result = run_helper(geoclue(lat=0.00001, lon=1.0))
    assert re.fullmatch(r"-?[0-9]+\.?[0-9]*", result.stdout.strip()), result.stdout


def test_exits_2_when_create_client_is_denied(geoclue):
    result = run_helper(geoclue(mode="deny-create"))
    assert result.returncode == 2
    assert "denied" in result.stderr


def test_exits_2_when_start_is_denied(geoclue):
    result = run_helper(geoclue(mode="deny-start"))
    assert result.returncode == 2


def test_exits_1_on_null_island(geoclue):
    result = run_helper(geoclue(lat=0.0, lon=0.0))
    assert result.returncode == 1
    assert "(0.0, 0.0)" in result.stderr


def test_exits_1_when_location_never_arrives(geoclue, tmp_path):
    fast = tmp_path / "helper"
    fast.write_text(HELPER.read_text().replace(
        "LOCATION_TIMEOUT_SECONDS = 30", "LOCATION_TIMEOUT_SECONDS = 1"))
    result = run_helper(geoclue(mode="never"), helper=fast)
    assert result.returncode == 1
    assert "timeout" in result.stderr


def test_exits_1_when_geoclue_is_not_running(private_bus):
    result = run_helper(private_bus)
    assert result.returncode == 1


def test_one_call_per_process_loses_the_client(geoclue):
    """Regression guard for the old helper's design (dakota#2060).

    Creating the client from one process and using it from another must fail,
    as it does on real GeoClue; the fake would otherwise not prove the fix.
    """
    address = geoclue()
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=address)
    gdbus = shutil.which("gdbus")
    if gdbus is None:
        pytest.skip("gdbus not installed")
    created = subprocess.run(
        [gdbus, "call", "--system", "--dest", "org.freedesktop.GeoClue2",
         "--object-path", "/org/freedesktop/GeoClue2/Manager",
         "--method", "org.freedesktop.GeoClue2.Manager.CreateClient"],
        env=env, capture_output=True, text=True, check=True)
    client = created.stdout.split("'")[1]
    time.sleep(0.2)
    second = subprocess.run(
        [gdbus, "call", "--system", "--dest", "org.freedesktop.GeoClue2",
         "--object-path", client, "--method", "org.freedesktop.GeoClue2.Client.Start"],
        env=env, check=False, capture_output=True, text=True)
    assert second.returncode != 0
