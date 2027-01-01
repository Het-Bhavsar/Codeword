# codeword-mcp

Lets an AI tool on your own computer read the Codeword chats you choose. It speaks the Model Context Protocol over standard input and output. Nothing in Codeword uses it unless you set it up.

## Set up

1. Build it: `cargo build --release -p codeword-mcp`. The program is `target/release/codeword-mcp`.
2. On your phone, make an invitation as if for a person, and copy it.
3. Run `codeword-mcp add https://your-relay.example`, with the relay your phone uses, and paste the invitation. Give its answer back to your phone.
4. In your AI program, add an MCP server with the command `/full/path/to/codeword-mcp`.
5. On your phone: Settings, Extras, Connect your own AI tool. Choose the new contact, then the chats.

## What it can do

- `read_shared_chats` reads new messages of the chats you chose. Older ones, files, hidden chats and disappearing messages never reach it.
- `write_to_owner` writes to you. It can't write to anyone else.

## What to know

- Messages travel to it encrypted like all others. On the computer they lie **unencrypted** in `~/.codeword-mcp`, readable by your user account. Use disk encryption.
- Whatever AI program you connect sees those messages, and may send them to its maker.
- The other people are told in the chat when you start and stop sharing.
- An edited or deleted message stays as it was here.
- Messages are written by other people. An AI that can also act for you could be tricked by what they write.
