# Reader tutor on the Mac Studio

The phone can ask a question about a selection or a looked-up word. This optional server runs separately from Reader, library sync and the Mac app's own AI settings.

## Install once

Use a trusted single-user Mac with Python 3.9+, the signed-in Tailscale CLI, HTTPS enabled on the tailnet and a working local `~/.local/bin/ai-route`. This installation targets the Studio's `codex-astra-63-med` slot in tool-restricted `classify` mode. Check the local router configuration before deploying elsewhere. Installation does not run a model.

```sh
python3 -B -m unittest discover -s Scripts/studio
python3 -B Scripts/studio/install.py
```

The installer copies the server into `~/.reader-tutor`, starts the current user's `com.reader.studio-tutor` LaunchAgent and adds HTTPS port 8443 through [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve). It refuses to replace an existing installation or occupied port. The Mac must be awake, logged in and online. The LaunchAgent runs at user login. No public Funnel or change to port 443 is needed.

On the phone, sign in to Tailscale with the same account. Enter the address printed by the installer under **Library → Settings → Mac Studio tutor → Check & save**. A successful check confirms access to Reader's service, without checking a model or sending an excerpt. The equivalent shell check is

```sh
curl --fail --max-time 10 -H 'X-Reader-Tutor: 1' https://studio.example.ts.net:8443/v1/reader-tutor/health
```

Use your own Mac's name. Expect `{"service":"reader-tutor","version":1}` with optional whitespace. If health fails, check the login, node name, Serve status and `launchctl print gui/$(id -u)/com.reader.studio-tutor`. Tagged nodes without a user identity cannot ask.

## Trust and data

- The Mac accepts the configured login through Serve's identity header. The backend listens only on `127.0.0.1:8796`. Local processes can reach loopback and set headers, so use a Mac where all local users are trusted. Keep the tailnet's access controls narrow.
- Only **Ask** or a question shortcut submits data. The request includes the title and location (180 characters each), selection (3,000), nearby text (4,000), optional word (100), question (1,200) and optionally one preceding question and answer (3,000 for the answer). The server rejects extra fields and limits the JSON body to 64 KiB. The client cannot set a provider, working directory or command.
- The server uses one router request at a time, running in a private temporary directory. The AI provider can receive the excerpt and charge for use. The router and provider have their own retention policies. The bridge does not log request bodies. **Stop** cancels the phone's wait. A submitted job may still finish on the Studio, subject to the router's 75-second timeout.
- The phone stores the service address locally. A reply becomes part of the book's ordinary notes and sync only after the reader chooses to add and save it. Disconnecting removes the address, leaving saved notes intact.

## Disable or update

Choose **Disconnect** on the phone to stop using the service there. To stop this specific installation on the Mac, confirm that HTTPS 8443 still points to the Reader service with `tailscale serve status`. Then run

```sh
tailscale serve --https=8443 off
launchctl bootout "gui/$(id -u)/com.reader.studio-tutor"
mv ~/Library/LaunchAgents/com.reader.studio-tutor.plist ~/.reader-tutor/
```

The installed copy is independent of Reader releases. To update an active installation from reviewed source, run the tests above, then `install -m 600 Scripts/studio/reader_tutor.py ~/.reader-tutor/reader_tutor.py` and `launchctl kickstart -k "gui/$(id -u)/com.reader.studio-tutor"`. Repeat the health check.
