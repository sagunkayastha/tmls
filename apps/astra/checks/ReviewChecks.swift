// Executed by check-linux.sh with the app's actual Swift value types.
let yes = Choice(number: 1, label: "Yes")
let no = Choice(number: 2, label: "No")
let question = Dialog(question: "Proceed?", title: "Command",
                      lines: ["   echo one \\", "     && echo two", "", "   echo three"],
                      choices: [yes, no])

func check(_ expected: ReviewSnapshot.Availability, shown: Dialog = question,
           live: Asking? = nil, online: Bool = true, waiting: Bool = true,
           pane: String? = "one", chat: String? = "a") {
    let snapshot = ReviewSnapshot(dialog: shown, pane: "one", chat: "a", prompt: nil)
    let actual = snapshot.availability(online: online, waiting: waiting,
                                       asking: live ?? .permission(dialog: shown), pane: pane, chat: chat)
    precondition(actual == expected, "Expected \(expected), got \(actual)")
}

let snapshot = ReviewSnapshot(dialog: question, pane: "one", chat: "a", prompt: nil)
precondition(snapshot.command == "echo one \\\n  && echo two\n\necho three")
check(.ready)
check(.disconnected, online: false)
check(.changed, waiting: false)
check(.changed, pane: "two")
check(.changed, chat: nil)
check(.changed, live: .nothing)
check(.changed, live: .unclear)
var changed = question
changed.lines[1] = "     && echo different"
check(.changed, live: .permission(dialog: changed))
changed.lines = [" ", "\t", ""]
check(.unreadable, shown: changed)
for choices in [[yes], [no, yes], [yes, yes]] {
    changed = question
    changed.choices = choices
    check(.unreadable, shown: changed)
}
print("13 review checks passed")
