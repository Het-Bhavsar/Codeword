# Your own Codeword server

One small program for Linux, Windows or a Mac. Once your phones use it, everything they send over the internet goes through your computer, and nothing goes through mine: messages, photos, files, voice notes and usernames.

Before you start:

- **Everyone you want to chat with over the internet has to use the same server.** Someone on another server can still reach you over Bluetooth when they are near.
- **The computer has to stay on.** While it is off, messages wait on the phones.
- **On an iPhone, new messages don't show while Codeword is closed.** Waking a closed iPhone takes the app's own Apple key, and a private server doesn't have it. Messages arrive when you open the app. Android phones are not affected.
- The server can't read anything. Whoever runs it can see internet addresses, times and sizes.

## 1. Get the program

Download it from [Releases](https://github.com/Het-Bhavsar/Codeword/releases/tag/server):

| Your computer | File |
|---|---|
| Linux, most computers | `codeword-server-linux-x64` |
| Linux on ARM, such as a Raspberry Pi with a 64-bit system | `codeword-server-linux-arm64` |
| Windows 10, 11 or Server | `codeword-server-windows-x64.exe` |
| Mac | `codeword-server-mac` |

Put it into its own folder. It keeps everything in a folder called `codeword-data` next to it. On Linux and a Mac, allow it to run first:

    chmod +x codeword-server-*

Windows and macOS may warn you, because I haven't paid for a certificate that vouches for the program. `SHA256SUMS` in the same place lets you check that your download is complete. You can also build it yourself: `cargo build --release -p codeword-server`.

The examples below say `./codeword-server`. Use the name of your file, and `.\` instead of `./` on Windows.

## 2. Give it an address

Phones need an `https://` address that works from everywhere. Pick one of these.

### At home, without an address of your own

[Tailscale Funnel](https://tailscale.com/docs/features/tailscale-funnel) gives your computer one and needs no changes to your router. Tailscale says it is available on all its plans, and that it can't read what passes through. It is still a beta, and it has a speed limit that they don't name.

1. Install Tailscale on that computer and sign in.
2. Run this, and say yes if it asks to turn Funnel on. It shows your address, which ends in `.ts.net`. It keeps working after a restart.

       tailscale funnel --bg localhost:8787

3. Start the server with that address:

       ./codeword-server --behind https://my-pc.example.ts.net

To take the address away again: `tailscale funnel --bg localhost:8787 off`.

### On a rented server, or anywhere the internet can reach

Point a name such as `chat.example.com` at the computer, and let port 443 through its firewall. Then:

    sudo ./codeword-server chat.example.com

It gets a free certificate from Let's Encrypt by itself and renews it. It first asks whether you accept their terms. `--agree` says yes in advance.

### Behind a web server you already have

Send a whole name to `127.0.0.1:8787` and start it with `--behind https://chat.example.com`. In Caddy that is:

    chat.example.com {
        reverse_proxy 127.0.0.1:8787
    }

In nginx, put this line above your `server` block:

    limit_conn_zone $binary_remote_addr zone=codeword:10m;

and this into the `server` block that has your certificate:

    location / {
        proxy_pass http://127.0.0.1:8787;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_read_timeout 300s;
        client_max_body_size 32m;
        limit_conn codeword 256;
        access_log off;
    }

With any other web server, check these five things:

- **It replaces `X-Forwarded-For` with the caller's address,** or adds it at the end. It must never pass on what the caller wrote there. The limits against floods go by that address. If it is missing, everyone shares one limit, and the server says so in its window.
- **It doesn't write down the addresses people ask for.** The key from your join code is part of each one, so a log of them is a list of keys. Caddy writes no such log unless you turn it on. nginx does, which is why it is off above. Both still note an address when something goes wrong, so keep their logs to yourself.
- **It waits at least four minutes for an answer.** Phones keep a request open that long to hear about messages at once.
- **It limits how many connections one caller may have.** To this server they all look like they come from your web server, so it can't do that itself, and one computer could take every place. Caddy has no such setting of its own.
- **Nobody can reach port 8787 around it.**

## 3. Join with your phones

The window shows a join code, also as a picture. On each phone: **Settings, Server, Use a private server**, then scan it. On a new phone you can do that on the very first screen. People who joined can pass the code on from the same place.

The code is the key to your server, so give it only to people you want on it. `./codeword-server --code` shows it again. `./codeword-server --new-code` makes a new one and locks out everyone who has only the old one, yourself too.

## Keep it running

**Linux**, as a service. Put the program into `/usr/local/bin/codeword-server` and this into `/etc/systemd/system/codeword.service`, with your own address in it:

    [Unit]
    Description=Codeword server
    Wants=network-online.target
    After=network-online.target

    [Service]
    ExecStart=/usr/local/bin/codeword-server --data /var/lib/codeword --agree chat.example.com
    DynamicUser=yes
    StateDirectory=codeword
    AmbientCapabilities=CAP_NET_BIND_SERVICE
    Restart=always

    [Install]
    WantedBy=multi-user.target

At home with Tailscale, the line is `ExecStart=/usr/local/bin/codeword-server --data /var/lib/codeword --behind https://my-pc.example.ts.net`. Then:

    sudo systemctl enable --now codeword
    sudo codeword-server --data /var/lib/codeword --code

**Windows**, from the start of the computer, without anyone signed in. Start the server once by hand first, so that it knows its address. Then open PowerShell as administrator, with your own folder in the first line:

    $run = New-ScheduledTaskAction -Execute "C:\Codeword\codeword-server.exe"
    $when = New-ScheduledTaskTrigger -AtStartup
    $how = New-ScheduledTaskSettingsSet -ExecutionTimeLimit 0 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 99 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName "Codeword server" -Action $run -Trigger $when -Settings $how -User "SYSTEM"
    Start-ScheduledTask -TaskName "Codeword server"

Keep that folder where only administrators can change files, and stop the computer from going to sleep.

**Docker:** `docker build -f server/Dockerfile -t codeword-server .` from the top folder of the code, then

    docker run -d --restart always -p 443:443 -v codeword:/data codeword-server --agree chat.example.com

## Good to know

- Messages and files wait for up to three days, 512 MB in total. `--store-mb 2000` allows more. What doesn't fit is refused, and the phones try again.
- A copy of `codeword-data` is a complete backup. Your chats are not in it. They are only on the phones.
- Usernames belong to one server. When you change servers, the app takes yours along if nobody there has it.
- It takes up to 4,096 connections at once, and 256 from one internet address if nothing stands in front of it. Strangers without the code are cut off within 20 seconds. Many computers together can still keep it busy, as with any server at home.
- It's new. It was tested with pretend phones on real Linux, Windows and Mac computers, and nobody outside has checked its security yet.
