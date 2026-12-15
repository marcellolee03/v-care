"""Send Greenbone Management Protocol requests through Docker."""

import json
import subprocess
import xml.etree.ElementTree as ET

# Run this client inside gvmd, where the manager's Unix socket is available.
GMP_CLIENT = """
import json
import socket
import sys
import xml.etree.ElementTree as ET


def exchange(connection, command):
    connection.sendall(command.encode())
    parser = ET.XMLPullParser(events=("start", "end"))
    depth = 0
    while data := connection.recv(65536):
        parser.feed(data)
        for event, element in parser.read_events():
            depth += 1 if event == "start" else -1
            if depth == 0:
                if not element.get("status", "").startswith("2"):
                    sys.exit(element.get("status_text") or "Invalid Greenbone response")
                return element
    sys.exit("Greenbone closed the GMP connection")


auth, command = json.load(sys.stdin)
with socket.socket(socket.AF_UNIX) as connection:
    connection.settimeout(30)
    connection.connect("/run/gvmd/gvmd.sock")
    exchange(connection, auth)
    print(ET.tostring(exchange(connection, command), encoding="unicode"))
"""


def gmp_request(manager: str, username: str, password: str, command: str) -> ET.Element:
    auth = ET.Element("authenticate")
    credentials = ET.SubElement(auth, "credentials")
    ET.SubElement(credentials, "username").text = username
    ET.SubElement(credentials, "password").text = password

    response = subprocess.check_output(
        ["docker", "exec", "-i", manager, "python3", "-c", GMP_CLIENT],
        input=json.dumps([ET.tostring(auth, encoding="unicode"), command]),
        text=True,
    )
    return ET.fromstring(response)
