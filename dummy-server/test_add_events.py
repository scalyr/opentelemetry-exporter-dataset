"""Tests for the /api/addEvents endpoint.

The requests mirror what dataset-go (the collector's DataSet client) sends:
gzip-compressed JSON whose optional fields are tagged `omitempty`, see
dataset-go/pkg/api/add_events/add_events.go.
"""

import gzip
import json
import unittest

import ddt
import main
from fastapi.testclient import TestClient

USER_AGENT = "dataset-go;0.20.0;test;linux;amd64;OtelCollector;logs"


def request(**overrides):
    body = {
        "token": "fakeToken",
        "session": "session-1",
        "sessionInfo": {"serverHost": "collector-host"},
        "events": [
            {
                "thread": "TL",
                "log": "LL",
                "sev": 3,
                "ts": "1700000000000000000",
                "attrs": {"message": "hello"},
            }
        ],
        "threads": [{"id": "TL", "name": "logs"}],
        "logs": [{"id": "LL", "attrs": {"logfile": "/var/log/a.log"}}],
    }
    body.update(overrides)
    return {k: v for k, v in body.items() if v is not OMIT}


OMIT = object()


@ddt.ddt
class AddEventsTest(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(main.app)
        main.response_params = main.Parameters()

    def post(self, body, gzipped=True):
        data = json.dumps(body).encode("utf-8")
        headers = {"Content-Type": "application/json", "User-Agent": USER_AGENT}
        if gzipped:
            data = gzip.compress(data)
            headers["Content-Encoding"] = "gzip"
        return self.client.post("/api/addEvents", content=data, headers=headers)

    # --- Happy path -------------------------------------------------------

    def test_collector_request_is_accepted_and_counted(self):
        before = main.events_stats[USER_AGENT]["success"]
        response = self.post(request())
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["status"], "success")
        self.assertEqual(main.events_stats[USER_AGENT]["success"], before + 1)

    # --- Sad path ---------------------------------------------------------

    @ddt.data(
        ("token", OMIT),
        ("session", OMIT),
        ("sessionInfo", "not-an-object"),
        ("events", [{"thread": "TL"}]),  # attrs is required
        ("events", "not-a-list"),
    )
    @ddt.unpack
    def test_invalid_request_is_rejected_with_422(self, field, value):
        response = self.post(request(**{field: value}))
        self.assertEqual(response.status_code, 422, response.text)
        self.assertEqual(response.json()["status"], "10422")

    def test_configured_error_code_is_returned(self):
        main.response_params.http_code = 429
        main.response_params.retry_after_s = 30
        response = self.post(request())
        self.assertEqual(response.status_code, 429)
        self.assertEqual(response.headers["Retry-After"], "30")

    # --- Edge cases: every omitempty field may be missing -----------------

    @ddt.data(
        {"sessionInfo": OMIT},
        {"sessionInfo": {}},
        {"sessionInfo": None},
        {
            "sessionInfo": {
                "serverHost": "h",
                "serverType": "t",
                "serverId": "i",
                "region": "r",
            }
        },
        {"sessionInfo": {"serverHost": "h", "unknownKey": 1}},
        {"events": OMIT, "threads": OMIT, "logs": OMIT},
        {"events": []},
        {"events": [{"attrs": {"message": "only attrs, sev 0 omitted"}}]},
    )
    def test_omitted_or_unusual_optional_fields_are_accepted(self, overrides):
        response = self.post(request(**overrides))
        self.assertEqual(response.status_code, 200, response.text)

    def test_uncompressed_request_is_accepted(self):
        response = self.post(request(), gzipped=False)
        self.assertEqual(response.status_code, 200, response.text)

    # --- Conformance: the response matches the addEvents response schema --

    def test_response_matches_add_events_response_model(self):
        response = self.post(request())
        parsed = main.AddEventsResponse.model_validate(response.json())
        self.assertEqual(parsed.message, "success")
        self.assertGreater(parsed.bytesCharged, 0)


if __name__ == "__main__":
    unittest.main()
