## procscan — process-tree and listening-port discovery for the sidebar.
##
## On Windows this uses pure WinAPI (CreateToolhelp32Snapshot + GetExtendedTcpTable)
## so no subprocess is spawned — eliminating the console-window flash that
## `wmic`/`netstat.exe` caused every few seconds. Linux keeps using the
## `/proc` + `ss` path in nimmux.nim (there is no window to flash there).

import std/tables

proc isInFamily*(parentOf: Table[int, int]; pid, rootPid: int): bool =
  ## True if `pid` is `rootPid` or a (transitive) descendant of it.
  ## The depth cap guards against PID-reuse cycles in the parent map.
  var cur = pid
  for _ in 0 ..< 20:
    if cur == rootPid: return true
    let p = parentOf.getOrDefault(cur, -1)
    if p <= 0 or p == cur: return false
    cur = p
  false

proc portsForRoot*(listeners: seq[tuple[port, pid: int]];
                   parentOf: Table[int, int]; rootPid: int): seq[string] =
  ## Listening ports owned by `rootPid` or any process in its family,
  ## de-duplicated, preserving discovery order.
  for l in listeners:
    if isInFamily(parentOf, l.pid, rootPid):
      let s = $l.port
      if s notin result: result.add s

when defined(windows):
  import std/winlean

  # ── process tree via toolhelp snapshot (replaces `wmic`) ───────────────────
  const TH32CS_SNAPPROCESS = 0x00000002'i32

  type
    PROCESSENTRY32W = object
      dwSize: DWORD
      cntUsage: DWORD
      th32ProcessID: DWORD
      th32DefaultHeapID: uint        # ULONG_PTR (pointer-sized)
      th32ModuleID: DWORD
      cntThreads: DWORD
      th32ParentProcessID: DWORD
      pcPriClassBase: int32          # LONG
      dwFlags: DWORD
      szExeFile: array[260, uint16]  # WCHAR[MAX_PATH]

  proc createToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): Handle
    {.stdcall, dynlib: "kernel32", importc: "CreateToolhelp32Snapshot".}
  proc process32FirstW(hSnapshot: Handle; lppe: ptr PROCESSENTRY32W): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "Process32FirstW".}
  proc process32NextW(hSnapshot: Handle; lppe: ptr PROCESSENTRY32W): WINBOOL
    {.stdcall, dynlib: "kernel32", importc: "Process32NextW".}

  proc winParentPidMap*(): Table[int, int] =
    ## Map of every process's PID → parent PID (no subprocess, no window).
    let snap = createToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    if snap == INVALID_HANDLE_VALUE: return
    defer: discard closeHandle(snap)
    var pe: PROCESSENTRY32W
    pe.dwSize = DWORD(sizeof(PROCESSENTRY32W))
    if process32FirstW(snap, addr pe) == 0: return
    while true:
      result[int(pe.th32ProcessID)] = int(pe.th32ParentProcessID)
      if process32NextW(snap, addr pe) == 0: break

  # ── listening TCP ports via iphlpapi (replaces `netstat.exe -ano`) ─────────
  const TCP_TABLE_OWNER_PID_LISTENER = 3'i32

  proc getExtendedTcpTable(pTcpTable: pointer; pdwSize: ptr DWORD; bOrder: WINBOOL;
                           ulAf: uint32; tableClass: int32; reserved: uint32): DWORD
    {.stdcall, dynlib: "iphlpapi", importc: "GetExtendedTcpTable".}

  proc decodePort(dw: uint32): int {.inline.} =
    ## dwLocalPort holds the port in network byte order in its low word.
    int(dw and 0xFF) shl 8 or int((dw shr 8) and 0xFF)

  proc queryTcp(af: uint32; rowSize, portOff, pidOff: int;
                res: var seq[tuple[port, pid: int]]) =
    var size: DWORD = 0
    discard getExtendedTcpTable(nil, addr size, 0, af,
                                TCP_TABLE_OWNER_PID_LISTENER, 0)
    if size == 0: return
    var buf = newSeq[byte](int(size))
    if getExtendedTcpTable(addr buf[0], addr size, 0, af,
                           TCP_TABLE_OWNER_PID_LISTENER, 0) != 0:
      return
    let n = int(cast[ptr uint32](addr buf[0])[])  # dwNumEntries
    var off = 4
    for _ in 0 ..< n:
      if off + rowSize > buf.len: break
      let dwPort = cast[ptr uint32](addr buf[off + portOff])[]
      let pid    = int(cast[ptr uint32](addr buf[off + pidOff])[])
      res.add (port: decodePort(dwPort), pid: pid)
      off += rowSize

  proc winTcpListeners*(): seq[tuple[port, pid: int]] =
    # IPv4 MIB_TCPROW_OWNER_PID: 24-byte rows, localPort @8, owningPid @20.
    queryTcp(2'u32, 24, 8, 20, result)
    # IPv6 MIB_TCP6ROW_OWNER_PID: 56-byte rows, localPort @20, owningPid @52.
    queryTcp(23'u32, 56, 20, 52, result)
