#!/usr/bin/env python3
"""A stand-in for Google's token endpoint, Gmail and Google Calendar, as far as PadDeck uses them, for the UI test.

    scripts/fake-google.py PORT_FILE

Listens on 127.0.0.1 on a port the system picks and writes the port to PORT_FILE. It accepts the refresh token
"ui-test-refresh" and serves an inbox with three unread conversations and the events of three calendars (two ticked
in Google Calendar, one not), timed from now.
Run the agent with --google-api http://127.0.0.1:PORT/ and a google.json signed in with that refresh token.
"""
import json
import sys
import time
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

ACCESS = "ui-test-access"
REFRESH = "ui-test-refresh"
SCOPES = ("openid email https://www.googleapis.com/auth/gmail.metadata "
          "https://www.googleapis.com/auth/calendar.calendarlist.readonly "
          "https://www.googleapis.com/auth/calendar.events.readonly")

# Newest first: id, conversation, From, Subject, minutes ago.
INBOX = [
    ("m4", "t-lunch", "=?UTF-8?Q?J=C3=BCrgen_M=C3=BCller?= <j@example.com>", "Lunch on Friday?", 12),
    ("m3", "t-lunch", "Jürgen Müller <j@example.com>", "Re: Lunch", 95),
    ("m2", "t-review", '"Dana Kim" <dana@example.com>', "Review: new panel layout", 60 * 3),
    ("m1", "t-order", "<orders@shop.example>", "Your order has shipped", 60 * 26),
]
STARTED = time.time()

CALENDARS = [
    {"id": "jane@example.com", "summary": "jane@example.com", "summaryOverride": "Jane",
     "backgroundColor": "#9fe1e7", "primary": True, "selected": True},
    {"id": "team@group.calendar.google.com", "summary": "Team", "backgroundColor": "#f83a22", "selected": True},
    # Not ticked in Google Calendar: read only for a widget that chose it.
    {"id": "holidays@group.v.calendar.google.com", "summary": "Holidays", "backgroundColor": "#16a765"},
]


def events(calendar, start):
    def at(minutes):
        return {"dateTime": (start + timedelta(minutes=minutes)).isoformat().replace("+00:00", "Z")}

    if calendar == "jane@example.com":
        return [{"id": "standup", "status": "confirmed", "summary": "Standup", "start": at(20), "end": at(35)}]
    if calendar == "team@group.calendar.google.com":
        return [{"id": "review", "status": "confirmed", "summary": "Design review", "location": "Room 4",
                 "start": at(150), "end": at(210)}]
    if calendar == "holidays@group.v.calendar.google.com":
        return [{"id": "market", "status": "confirmed", "summary": "Holiday market", "start": at(240), "end": at(300)}]
    return []


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        sys.stderr.write("%s %s\n" % (self.command, self.path.split("?")[0]))

    def send_json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        form = parse_qs(self.rfile.read(length).decode())
        path = urlparse(self.path).path
        if path == "/token":
            if form.get("grant_type") == ["refresh_token"] and form.get("refresh_token") == [REFRESH]:
                return self.send_json(200, {"access_token": ACCESS, "expires_in": 3599, "token_type": "Bearer",
                                            "scope": SCOPES})
            return self.send_json(400, {"error": "invalid_grant", "error_description": "Bad Request"})
        if path == "/revoke":
            return self.send_json(200, {})
        self.send_json(404, {"error": "not_found"})

    def do_GET(self):
        url = urlparse(self.path)
        path = unquote(url.path)
        query = parse_qs(url.query)
        if self.headers.get("Authorization") != "Bearer " + ACCESS:
            return self.send_json(401, {"error": {"code": 401, "status": "UNAUTHENTICATED",
                                                  "message": "Request had invalid authentication credentials."}})
        gmail = "/gmail/v1/users/me/"
        if path == gmail + "labels/INBOX":
            return self.send_json(200, {"id": "INBOX", "threadsUnread": 3, "messagesUnread": len(INBOX)})
        if path == gmail + "messages":
            return self.send_json(200, {"messages": [{"id": m[0], "threadId": m[1]} for m in INBOX]})
        if path.startswith(gmail + "messages/"):
            wanted = path[len(gmail + "messages/"):]
            for message_id, thread, sender, subject, minutes in INBOX:
                if message_id == wanted:
                    date = int((STARTED - minutes * 60) * 1000)
                    return self.send_json(200, {"id": message_id, "threadId": thread, "internalDate": str(date),
                                                "labelIds": ["INBOX", "UNREAD"], "payload": {"headers": [
                                                    {"name": "From", "value": sender},
                                                    {"name": "Subject", "value": subject}]}})
            return self.send_json(404, {"error": {"code": 404, "message": "Not Found"}})
        if path == "/calendar/v3/users/me/calendarList":
            return self.send_json(200, {"items": CALENDARS})
        if path.startswith("/calendar/v3/calendars/") and path.endswith("/events"):
            calendar = path[len("/calendar/v3/calendars/"):-len("/events")]
            start = datetime.fromisoformat(query.get("timeMin", [""])[0].replace("Z", "+00:00"))
            return self.send_json(200, {"items": events(calendar, start.astimezone(timezone.utc))})
        self.send_json(404, {"error": {"code": 404, "message": "Not Found"}})


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(sys.argv[1], "w") as port_file:
        port_file.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == "__main__":
    main()
