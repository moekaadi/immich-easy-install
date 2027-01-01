# Remote Access with Tailscale

Immich Easy Install publishes Immich on `127.0.0.1` only. Other devices cannot reach it by default, and this guide does not open a router port or create a public URL.

For access from your phone or laptop away from home, use **Tailscale Serve**. It puts Immich behind an HTTPS address that only devices in your own Tailscale network (your *tailnet*) can reach.

> [!WARNING]
> Do not forward port `2283` in your router, and do not use Tailscale Funnel. Funnel publishes a service to the public internet. Tailscale Serve keeps it private to your tailnet.

## How it works

```text
Phone/laptop with Tailscale
        │  HTTPS, private tailnet
        ▼
https://your-pc.your-tailnet.ts.net
        │  Tailscale Serve on the Immich host
        ▼
http://127.0.0.1:2283  (Immich, still localhost-only)
```

Tailscale Serve terminates HTTPS with a certificate for your tailnet name and forwards the request to Immich on localhost. Immich keeps listening on `127.0.0.1`; no public interface is opened.

## Before you start

1. Install Tailscale on the Immich host and sign in.
2. Install Tailscale on the phone or laptop you will use to reach Immich and sign in to the same tailnet.
3. In the Tailscale admin console, enable **MagicDNS** and **HTTPS certificates** for the tailnet. Tailscale Serve needs HTTPS to issue the certificate.
4. Confirm Immich is running locally on the host at `http://localhost:2283` (or the port you chose).

The commands below use the default web port `2283`. If you changed the port, read `IMMICH_WEB_PORT` from `.env` (`~/immich/.env` on Linux, `%USERPROFILE%\immich\.env` on Windows) and substitute that number.

## Linux

Run on the Immich host:

```bash
tailscale status
tailscale serve --bg 2283
tailscale serve status
```

If Tailscale reports a permission error, run the same `tailscale serve` command with `sudo`. `--bg` keeps Serve running in the background and across reboots while Tailscale is running. Without `--bg`, Serve runs only until you press Ctrl+C.

If HTTPS is not enabled yet, the Tailscale client may offer to enable it interactively. If it cannot, turn on HTTPS certificates in the admin console and run the command again.

## Windows

Open PowerShell **as Administrator** on the Immich host and run:

```powershell
tailscale status
tailscale serve --bg 2283
tailscale serve status
```

`tailscale serve status` should show an HTTPS address like:

```text
https://your-pc.your-tailnet.ts.net
|-- / proxy http://127.0.0.1:2283
```

## Connect

On a phone or laptop with Tailscale connected, open the `https://your-pc.your-tailnet.ts.net` address in a browser. In the Immich mobile app, enter that same HTTPS URL as the server endpoint. Do not add `:2283` to the end; Serve is listening on HTTPS port 443.

If the page does not load:

- Confirm Tailscale is connected on both devices: `tailscale status`.
- Confirm Serve is configured: `tailscale serve status`.
- Confirm Immich is running on the host: `docker compose ps` from the install folder.
- Confirm you used the full MagicDNS name, not an IP address or `localhost`.

## Limit who can reach it

Tailscale Serve exposes the Immich UI and API to devices allowed by your tailnet. It does not replace Immich authentication: keep your Immich accounts protected and use a strong admin password.

Use [Tailscale ACLs](https://tailscale.com/kb/1018/acls) if you share a tailnet with other people or devices. For example, allow only your personal devices and the Immich host to talk to the host on the Serve port. If you share a single device with someone who should not reach Immich, check your device sharing settings first.

## Turn Serve off

To remove all Tailscale Serve configuration from the host:

```bash
tailscale serve reset
tailscale serve status
```

`tailscale serve reset` clears every Serve endpoint on that machine, so check `tailscale serve status` afterward. Immich itself keeps running on localhost.

## Notes and limits

- This is a private reverse proxy inside your tailnet, not a public web server.
- Devices that are not signed in to your tailnet cannot reach the Serve URL.
- Do not enable Tailscale Funnel for the Immich port.
- Tailscale Serve is optional. If you only use Immich on the same computer, keep using `http://localhost:2283`.
- These instructions were written against Tailscale's Serve command syntax as of January 2027. Run `tailscale serve --help` on your installed client if the command differs.
