import std/[unittest, tables]
import procscan

suite "procscan family walk":
  let parentOf = {2: 1, 3: 2}.toTable  # 1 ← 2 ← 3 (child → parent)

  test "root is in its own family":
    check isInFamily(parentOf, 1, 1)

  test "direct child is in family":
    check isInFamily(parentOf, 2, 1)

  test "grandchild is in family (transitive)":
    check isInFamily(parentOf, 3, 1)

  test "unknown pid is not in family":
    check not isInFamily(parentOf, 99, 1)

  test "unrelated known pid is not in family":
    let pm = {2: 1, 9: 7}.toTable
    check not isInFamily(pm, 9, 1)

  test "cycles terminate without hanging":
    let cyclic = {1: 2, 2: 1}.toTable
    check not isInFamily(cyclic, 1, 99)

suite "procscan ports for root":
  let parentOf = {2: 1, 3: 2}.toTable

  test "keeps ports owned by root or its descendants, drops others":
    let listeners = @[(port: 3000, pid: 3), (port: 5000, pid: 9), (port: 8080, pid: 2)]
    check portsForRoot(listeners, parentOf, 1) == @["3000", "8080"]

  test "de-duplicates ports across family members":
    let listeners = @[(port: 3000, pid: 2), (port: 3000, pid: 3)]
    check portsForRoot(listeners, parentOf, 1) == @["3000"]

  test "includes ports owned directly by root":
    let listeners = @[(port: 4000, pid: 1)]
    check portsForRoot(listeners, parentOf, 1) == @["4000"]

  test "returns empty when nothing matches":
    let listeners = @[(port: 9999, pid: 42)]
    check portsForRoot(listeners, parentOf, 1).len == 0
