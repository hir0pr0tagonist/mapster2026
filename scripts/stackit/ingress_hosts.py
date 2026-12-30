#!/usr/bin/env python3
"""Sets host names and TLS on the Ingress in a stream of JSON manifests.

Usage: ingress_hosts.py [--only-ingress] HOST ALIASES ISSUER (each may be empty)
"""
import json
import sys


def main():
    only_ingress = "--only-ingress" in sys.argv
    args = [a for a in sys.argv[1:] if a != "--only-ingress"]
    host, aliases, issuer = (args + ["", "", ""])[:3]
    hosts = [h.strip() for h in [host, *aliases.split(",")] if h.strip()] if host else []

    text = sys.stdin.read().strip()
    decoder = json.JSONDecoder()
    position, items = 0, []
    while position < len(text):
        while text[position].isspace():
            position += 1
        document, position = decoder.raw_decode(text, position)
        items.extend(document["items"] if document.get("kind") == "List" else [document])

    for item in items:
        if item["kind"] != "Ingress":
            continue
        http = item["spec"]["rules"][0]["http"]
        item["spec"]["rules"] = [{"host": h, "http": http} for h in hosts] or [{"http": http}]
        if hosts and issuer:
            item["metadata"].setdefault("annotations", {})["cert-manager.io/cluster-issuer"] = issuer
            item["spec"]["tls"] = [{"hosts": hosts, "secretName": "mapster-tls"}]

    if only_ingress:
        items = [item for item in items if item["kind"] == "Ingress"]
    json.dump({"apiVersion": "v1", "kind": "List", "items": items}, sys.stdout)


if __name__ == "__main__":
    main()
