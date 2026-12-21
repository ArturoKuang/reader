import { studioOrigin, studioRequest, tutorPayload } from "./studioTutor";

const name = "studio.example.ts.net";
const base = "https://" + name + ":8443";
const passage = { bookTitle: "Gravity", locationLabel: "p. 5", quote: "Sideways", context: "Falling sideways." };
const payload = tutorPayload(passage, "Why?");
const reply = (status: number, value: unknown) => async () => ({
  ok: status === 200, status, json: async () => value,
});

describe("private Studio tutor", () => {
  it("accepts only a Tailscale node on the dedicated HTTPS port", () => {
    expect(studioOrigin(" STUDIO.example.ts.net ")).toBe(base);
    expect(studioOrigin(base + "/")).toBe(base);
    for (const address of ["", "http://" + name, name + ":443", base + "/book", "www.example.org",
      name + "@other.example.ts.net", "localhost", name + ".org", name + "?debug", "a.b.c.ts.net"]) {
      expect(studioOrigin(address)).toBeNull();
    }
  });

  it("checks health without a request body or cookies", async () => {
    const signal = new AbortController().signal;
    const connected = await studioRequest(name, null, signal, async (url, init) => {
      expect(url).toBe(base + "/v1/reader-tutor/health");
      expect(init.method).toBe("GET");
      expect(init.body).toBeUndefined();
      expect(init.credentials).toBe("omit");
      expect(init.redirect).toBe("error");
      expect(init.headers).toEqual({ "Content-Type": "application/json", "X-Reader-Tutor": "1" });
      return reply(200, { service: "reader-tutor", version: 1 })();
    });
    expect(connected).toBe("Connected");
    await expect(studioRequest(name, null, signal, reply(200, { ok: true }))).rejects.toThrow(/Unexpected/);
  });

  it("sends only bounded fields and one exchange when the reader submits", async () => {
    const selection = { ...passage, localPath: "/private/book.epub", bookId: "private", quote: "🌏".repeat(4000) };
    const data = tutorPayload(selection, " Why? ", { question: "Before", answer: "x".repeat(5000) });
    expect(data).toEqual({ title: "Gravity", location: "p. 5", quote: "🌏".repeat(3000),
      context: "Falling sideways.", question: "Why?", word: "", previous: { question: "Before", answer: "x".repeat(3000) } });
    const answer = await studioRequest(base, data, new AbortController().signal, async (url, init) => {
      expect(url).toBe(base + "/v1/reader-tutor/ask");
      expect(init.method).toBe("POST");
      expect(JSON.parse(String(init.body))).toEqual(data);
      return reply(200, { answer: "  Orbital speed. " })();
    });
    expect(answer).toBe("Orbital speed.");
  });

  it("discards a late response after Stop", async () => {
    const controller = new AbortController();
    await expect(studioRequest(base, payload, controller.signal, async (_, init) => {
      controller.abort();
      expect(init.signal?.aborted).toBe(true);
      return reply(200, { answer: "Late" })();
    })).rejects.toThrow("Stopped.");
  });

  it.each([[403, "account"], [429, "busy"], [504, "too long"], [500, "unavailable"], [200, "Unexpected"]] as const)(
    "explains a failed request (%i) without showing server internals", async (status, message) => {
      await expect(studioRequest(base, payload, new AbortController().signal, reply(status, { debug: "private" })))
        .rejects.toThrow(message);
    });
});
