// Runs the real Rust engine through the plugin's Kotlin bridge: two phones add
// each other and one message crosses.
package dev.meshchat.mesh_ble

fun main(args: Array<String>) {
    System.load(args[0])
    fun node(b: Byte, name: String) = MeshNode.open(ByteArray(32) { b }, emptyList(), name) { 1_800_000_000 }!!
    val phones = listOf(node(1, "Asha"), node(2, "Ben"))
    val got = mutableListOf<String>()
    val disk = mutableMapOf<String, ByteArray>()
    val asked = mutableListOf<String>()

    fun run(from: Int, actions: List<Action>): String {
        var reply = ""
        val queue = ArrayDeque(actions.map { from to it })
        while (queue.isNotEmpty()) {
            val (i, a) = queue.removeFirst()
            when (a) {
                is Action.Write -> queue += phones[1 - i].chunk(7, a.chunk).map { 1 - i to it }
                is Action.Event -> got += "$i ${a.json}"
                is Action.Reply -> reply = a.json
                is Action.Save -> if (i == 1) disk[a.name] = a.data
                is Action.SaveBackup -> disk["backup"] = a.data
                is Action.Http -> asked += "${a.method} ${a.url} ${a.body.size}"
                else -> {}
            }
        }
        return reply
    }
    fun card(reply: String) = Regex("\"card\":\"([^\"]+)\"").find(reply)!!.groupValues[1]

    val invite = card(run(0, phones[0].command("""{"cmd":"invite"}""")))
    val answer = card(run(1, phones[1].command("""{"cmd":"accept","card":"$invite"}""")))
    run(0, phones[0].command("""{"cmd":"finish","card":"$answer"}"""))
    run(1, phones[1].linkUp(7, false, 509))
    run(0, phones[0].linkUp(7, true, 509))
    run(0, phones[0].command("""{"cmd":"send","contact":1,"text":"નમસ્તે from Kotlin"}"""))
    check(got.any { it.startsWith("1 ") && "નમસ્તે from Kotlin" in it }) { got }
    val junk = listOf(byteArrayOf(1), byteArrayOf(2), ByteArray(0))
    check(MeshNode.open(ByteArray(32) { 1 }, junk, "") { 0 } == null)

    run(1, phones[1].command("""{"cmd":"set_pin","pin":"246810"}"""))
    val files = listOf(disk["state"]!!, disk["vault"]!!, ByteArray(0))
    val again = MeshNode.open(ByteArray(32) { 2 }, files, "") { 1_800_000_000 }!!
    check("\"locked\":true" in run(1, again.command("""{"cmd":"status"}""")))
    run(1, again.command("""{"cmd":"unlock","pin":"246810"}"""))
    check("\"locked\":false" in run(1, again.command("""{"cmd":"status"}""")))

    val words = Regex("\"words\":\"([^\"]+)\"").find(run(0, phones[0].command("""{"cmd":"new_recovery"}""")))!!.groupValues[1]
    run(0, phones[0].command("""{"cmd":"keep_recovery","words":"$words"}"""))
    check(MeshNode.recover(ByteArray(32) { 3 }, "$words x", disk["backup"]!!) { 0 } == null)
    val back = MeshNode.recover(ByteArray(32) { 3 }, words, disk["backup"]!!) { 1_800_000_000 }!!
    check("\"has_recovery\":false" in run(0, back.command("""{"cmd":"status"}""")))

    run(0, phones[0].command("""{"cmd":"set_relay","url":"https://relay.example"}"""))
    val send = """{"cmd":"send_file","contact":1,"name":"a.bin","mime":"x/y","caption":""}"""
    check("\"file\":\"" in run(0, phones[0].command(send, ByteArray(50_000) { 7 })))
    run(0, phones[0].tick(true))
    check(asked.any { it.startsWith("POST https://relay.example/u/") }) { asked }
    check(phones[0].answered(999, null).isEmpty() && phones[0].openFile(byteArrayOf(1, 2)) == null)
    check(phones[0].command("""{"cmd":"wipe"}""").first() is Action.Wipe)
    phones[0].close()
    println("Kotlin bridge: message, PIN, recovery, file and wipe work")
}
