@testable import JugiCore
import Testing

struct ShellProgramsTests {
    /// The forms that agents write, each beside the programs that bash runs for it, in order. Where bash would run only
    /// one branch, the programs of every branch count, since the agent wrote them all. A word in quotes, in a
    /// here-document, or in a comment runs nothing, so each row hides a word there that would be a program if it ran.
    @Test(arguments: [
        // Assignments before the program.
        ("FOO=1 make test", ["make"]),
        (#"FOO=1 BAR="a b" make test"#, ["make"]),
        ("NODE_ENV=test DEBUG= npm test", ["npm"]),
        ("PATH+=:/opt/bin npm test", ["npm"]),
        ("token=$(gh auth token)", ["gh"]),
        // Reserved words and the words that they own.
        (#"for f in *.md; do wc -l "$f"; done"#, ["wc"]),
        ("for name in linear notion\ndo\n  echo \"$name\"\ndone", ["echo"]),
        ("for ((i = 0; i < 3; i++)); do echo $i; done", ["echo"]),
        ("if git diff --quiet; then echo same; elif test -f x; then cat x; else exit 1; fi", ["git", "echo", "test", "cat", "exit"]),
        (#"while read -r line; do echo "$line"; done < list.txt"#, ["read", "echo"]),
        ("until curl -s localhost:8080; do sleep 1; done", ["curl", "sleep"]),
        ("case \"$1\" in\n  linear|notion) npm start ;;\n  (stop) kill \"$pid\" ;;\n  *) echo usage ;;\nesac", ["npm", "kill", "echo"]),
        ("! git diff --quiet", ["git"]),
        ("{ git status; git log -1; } > out.txt", ["git", "git"]),
        ("time git status", ["git"]),
        ("time -p make", ["make"]),
        ("[[ -n $(git status --short) ]] && ls", ["git", "ls"]),
        ("linear() { git status; }", ["git"]),
        ("function linear { npm test; }", ["npm"]),
        // Redirections and their targets.
        ("npm run build 2>&1 | tail -20", ["npm", "tail"]),
        ("> linear git status", ["git"]),
        ("make >> build.log 2> linear", ["make"]),
        ("2> linear make", ["make"]),
        ("sort < linear", ["sort"]),
        ("make &> linear; git status", ["make", "git"]),
        ("echo hi >| linear", ["echo"]),
        (#"jq .name <<< "$json""# + "\ngit status", ["jq", "git"]),
        ("<<< linear cat", ["cat"]),
        // Here-documents.
        ("cat <<EOF\nlinear sync\nEOF\ngit status", ["cat", "git"]),
        ("cat > notes.md <<'EOF'\nlinear sync\nEOF\ngit status", ["cat", "git"]),
        ("cat > notes.md <<\"EOF\"\nlinear sync\nEOF\ngit status", ["cat", "git"]),
        ("cat <<-EOF\n\tlinear sync\n\tEOF\ngit status", ["cat", "git"]),
        ("cat <<A <<B\nlinear sync\nA\nnotion sync\nB\ngit status", ["cat", "git"]),
        ("cat <<EOF\nEOF \n EOF\nlinear sync\nEOF\ngit status", ["cat", "git"]),
        ("cat <<EOF\n$(gh auth status)\nEOF", ["cat", "gh"]),
        ("cat <<'EOF'\n$(gh auth status)\nEOF", ["cat"]),
        ("git commit -m \"$(cat <<'EOF'\nlinear sync\nEOF\n)\"", ["git", "cat"]),
        (#"echo "a <<EOF b""# + "\ngh auth status", ["echo", "gh"]),
        // Quotes.
        ("echo 'done; linear sync'", ["echo"]),
        (#"echo "done; linear sync""#, ["echo"]),
        (#"echo "it's done"; gh auth status"#, ["echo", "gh"]),
        (#"echo $'it\'s done'; gh auth status"#, ["echo", "gh"]),
        (#"echo it\'s done; gh auth status"#, ["echo", "gh"]),
        (#"echo 'C:\'; gh auth status"#, ["echo", "gh"]),
        (#""git" status"#, ["git"]),
        // A backslash before a line break.
        ("git \\\n  push origin main", ["git"]),
        ("echo a \\\nlinear sync", ["echo"]),
        ("ls; \\\ngit status", ["ls", "git"]),
        ("cd /work && \\\n  git status", ["cd", "git"]),
        ("gi\\\nt status", ["git"]),
        // Comments, which start only at a word.
        ("npm test  # run first; linear sync runs later", ["npm"]),
        ("# linear sync\ngit status", ["git"]),
        ("echo a#b; ls", ["echo", "ls"]),
        // A quote after a backslash, and a `$` before the closing quote, inside double quotes.
        (#"python3 -c "print(\"hi\")"; ls"#, ["python3", "ls"]),
        (#"git commit -m "Fix: handle \"quoted\" names"; git push"#, ["git", "git"]),
        (#"grep -n "TODO$" notes.md && wc -l notes.md"#, ["grep", "wc"]),
        // Command substitution.
        (#"echo "$(git status)""#, ["echo", "git"]),
        ("echo `git status`", ["echo", "git"]),
        ("echo $(cd /work && git log -1)", ["echo", "cd", "git"]),
        ("diff <(sort a.txt) <(sort b.txt)", ["diff", "sort", "sort"]),
        // Programs by path, and names that only bash knows.
        ("/opt/homebrew/bin/gh pr list", ["gh"]),
        (#""$HOME/.local/bin/linear" issues"#, ["linear"]),
        (#""$(npm bin)/eslint" ."#, ["npm", "eslint"]),
        ("$EDITOR notes.md", [String]()),
        ("cmd=linear; $cmd sync", []),
        // Lists and pipelines.
        ("ls -la | head -20", ["ls", "head"]),
        ("(cd sub && make) || echo failed", ["cd", "make", "echo"]),
        ("npm start &\nsleep 2; curl localhost:8080", ["npm", "sleep", "curl"]),
    ])
    func eachFormRunsThePrograms(command: String, programs: [String]) {
        #expect(shellPrograms(command) == programs, "\(command)")
    }

    /// A command nested far deeper than agents write is read without running out of stack, to a depth well past what
    /// agents write, and nothing of it is read from that depth on.
    @Test func aCommandNestedTooDeepIsReadToADepth() {
        let nested = { (depth: Int) in "echo " + String(repeating: "\"$(", count: depth) + "ls" + String(repeating: ")\"", count: depth) }
        #expect(shellPrograms(nested(5)) == ["echo", "ls"])
        #expect(shellPrograms(nested(100_000)) == ["echo"])
    }

    /// The reader reads nested parts to a depth of 15 substitutions at most, and less when other nested parts sit between
    /// them. At a part nested deeper, it reads nothing more of the command, later lines included, or, inside backquotes
    /// or a here-document, nothing more of the innermost of them, however deep they nest.
    @Test func theReaderStopsAtTheNestingLimit() {
        let substitutions = { (depth: Int, after: String) in
            "echo " + String(repeating: "$(", count: depth) + "inner" + String(repeating: ")", count: depth) + after
        }
        #expect(shellPrograms(substitutions(15, "; after")) == ["echo", "inner", "after"])
        #expect(shellPrograms(substitutions(16, "; after")) == ["echo"])
        #expect(shellPrograms(substitutions(16, "\nafter")) == ["echo"])
        let quotesAtTheLimit = "echo " + String(repeating: "$(", count: 15) + #"echo "a"; after2"# + String(repeating: ")", count: 15) + "; after"
        #expect(shellPrograms(quotesAtTheLimit) == ["echo", "echo"])
        let quoted = { (depth: Int) in "echo " + String(repeating: "\"$(", count: depth) + "ls" + String(repeating: ")\"", count: depth) }
        #expect(shellPrograms(quoted(7)) == ["echo", "ls"])
        #expect(shellPrograms(quoted(8)) == ["echo"])
        let parameters = { (depth: Int) in
            "echo " + String(repeating: "${a:-", count: depth) + "x" + String(repeating: "}", count: depth) + "; after"
        }
        #expect(shellPrograms(parameters(15)) == ["echo", "after"])
        #expect(shellPrograms(parameters(16)) == ["echo"])
        #expect(shellPrograms(parameters(20_000)) == ["echo"])
        let backquotes = { (depth: Int) in
            (1...depth).reversed().reduce("inner") { inner, level in
                let quote = String(repeating: "\\", count: (1 << (level - 1)) - 1) + "`"
                return "echo " + quote + inner + quote
            } + "; after"
        }
        #expect(shellPrograms(backquotes(7)) == Array(repeating: "echo", count: 7) + ["inner", "after"])
        #expect(shellPrograms(backquotes(8)) == Array(repeating: "echo", count: 8) + ["after"])
        let hereDocuments = { (depth: Int) in
            "echo " + (0..<depth).map { "$(cat <<E\($0)\n" }.joined() + "inner\n"
                + (0..<depth).reversed().map { "E\($0)\n)" }.joined(separator: "\n") + "\nafter"
        }
        let fiveDeep = ["echo"] + Array(repeating: "cat", count: 5) + ["after"]
        #expect(shellPrograms(hereDocuments(5)) == fiveDeep)
        #expect(shellPrograms(hereDocuments(6)) == fiveDeep)
        #expect(shellPrograms(hereDocuments(1_000)) == fiveDeep)
    }
}
