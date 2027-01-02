<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/logo-on-dark.png">
    <img src="docs/media/logo-on-light.png" alt="Codeword" width="430">
  </picture>
</p>

<p align="center"><b>Private chats with the people you love. With or without internet.</b></p>

<p align="center">
  <img src="docs/media/how-it-travels.gif" alt="Most chat apps send your message through their server. Codeword goes straight to a friend who is near you." width="270">
  &nbsp;&nbsp;
  <img src="docs/media/first-minute.gif" alt="The first minute in Codeword: a PIN, a recovery key, and a chat" width="270">
</p>

## Why I'm making this

Technology is becoming part of everything we do, and now AI is too. I don't mind that. But some conversations are meant to stay off the track. When I talk to my family or my friends, I don't want a company in the middle, and I don't want an AI reading along.

So I want a safer way for us to reach the people we love. That's Codeword.

It's fully open source, because you shouldn't have to take my word for any of this. Anyone can look inside, and anyone can build their own.

## What it does

<p align="center">
  <img src="docs/media/chats.png" alt="Home screen, with the people near you floating on top" width="200">
  <img src="docs/media/chat.png" alt="A chat" width="200">
  <img src="docs/media/voice.png" alt="Voice notes, also as text" width="200">
  <img src="docs/media/offline.png" alt="Home screen without internet" width="200">
</p>

- **Works without internet.** If your friend is close, your text goes from your phone to theirs over Bluetooth. Other phones with Codeword can pass it along, but they can't read it.
- **Works with internet too.** Then you can also send photos, files and voice notes, as far away as you like. They pass through my server, locked, so it can't open them. If your friend's phone is off, they wait there for up to three days and are then deleted.
- **Or use your own server.** It's one small program for Linux, Windows or a Mac. Everything you send over the internet then goes through your computer, and nothing comes to mine. [How to set it up](server/README.md).
- **No phone number, no email.** You pick a name and start.
- **Usernames, if you want one.** Someone who knows it can ask to chat, and nothing happens until you say yes. There's no list to search.
- **No AI in your chats.** If you want to connect your own AI tool, you can. You choose the chats, and the other person gets told.
- **Groups, replies, reactions, pinned chats and disappearing messages.**
- **Your picture and bio** are seen only by people you added.

<p align="center">
  <img src="docs/media/info.png" alt="Checking that you are talking to the right person" width="200">
  <img src="docs/media/hidden.png" alt="Hidden chats" width="200">
  <img src="docs/media/devices.png" alt="Your other devices" width="200">
  <img src="docs/media/sos.png" alt="Calling for help nearby" width="200">
</p>

- **Locked with your PIN,** and your face or finger if you want. There's a second PIN that opens an empty app, in case someone forces you.
- **Hidden chats** that nobody sees over your shoulder.
- **Warnings about fake links and bad files.** The check happens on your phone, and nobody is told.
- **Use it on more than one device.** You can remove any of them at any time.
- **A recovery key** of 24 words, so a lost phone isn't a lost account.
- **Getting a new phone?** Hold the two side by side, scan two codes, and your chats, photos, files and groups move over. It works between iPhone and Android. They travel locked, and the old phone erases itself at the end.
- **Call for help nearby,** even with no network. This one is public on purpose, so anyone close can come.
- **Voice notes as text,** made on your phone. It's off until you turn it on.

**Coming soon:** sending through Tor, so that not even the server sees your internet address.

## About quantum computers

One day, very strong computers may be able to open the locks we use today. Someone could even save your messages now and open them later.

So I didn't want to wait. Codeword puts a second lock around your private messages, made for exactly that day. It's called ML-KEM-1024, and 1024 is the strongest level it comes in.

It isn't everywhere yet. When you add someone, the first hello still uses today's normal locks, and the second lock starts once both phones have answered each other. I want to fix that too.

## Where it stands today

I want to be straight with you:

- This is an early test version. It passes its tests on pretend phones, but it hasn't been proven on real ones yet.
- No outside expert has checked the security. Please don't trust it with something that could hurt you.
- No app can make you invisible. Someone near you can notice that your phone uses Bluetooth, and the server that passes on internet messages can see internet addresses and times. It can't see what you write.
- The pictures here come from the app, with made-up people.

## Try it or help

If you know how to build apps, start with [how it's built](docs/BUILDING.md). If you find a security problem, please tell me privately with **Report a vulnerability** under the Security tab, so it can be fixed before others use it.

If you just like the idea, tell a friend.

I'm [Het Bhavsar](https://github.com/Het-Bhavsar). I started Codeword and I look after it.

Codeword is free to use, change and share under the [Apache 2.0 licence](LICENSE).
