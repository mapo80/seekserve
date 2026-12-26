package org.seekserve.playerlab

fun main() {
    val tally = FdTally()
    val synthetic = listOf(
        "socket:[12345]" to "fdSocket", "pipe:[67890]" to "fdPipe",
        "anon_inode:[eventfd]" to "fdEventfd", "anon_inode:[eventpoll]" to "fdEpoll",
        "anon_inode:sync_file" to "fdFence", "anon_inode:[sync_file]" to "fdFence",
        "/dmabuf:synthetic" to "fdDmabuf", "anon_inode:dmabuf" to "fdDmabuf",
        "/dev/dri/renderD128" to "fdGpu", "/dev/kgsl-3d0" to "fdGpu",
        "/dev/goldfish_pipe" to "fdEmulator", "/dev/video0" to "fdVideo",
        "/dev/ashmem/synthetic" to "fdAshmem", "/memfd:synthetic (deleted)" to "fdMemfd",
        "/dev/binder" to "fdBinder", "anon_inode:[timerfd]" to "fdAnon",
        "/dev/null" to "fdDevice", "/data/synthetic/file.mp4" to "fdFile",
        "synthetic" to "fdOther"
    )
    for ((target, _) in synthetic) tally.record(target)
    tally.inaccessible(gone = true)
    tally.inaccessible(gone = false)
    val report = tally.summary()
    check(report.matches(Regex("( fd[A-Za-z]+=[0-9]+)+")))
    val entries = report.trim().split(" ").associate {
        it.substringBefore("=") to it.substringAfter("=").toInt()
    }
    check(entries == synthetic.groupingBy { it.second }.eachCount() +
        mapOf("fdGone" to 1, "fdUnreadable" to 1))
    check(entries.values.sum() == synthetic.size + 2)
    check(!report.contains("synthetic") && !report.contains("12345"))
    println("PASS 21 synthetic descriptors, aggregate-only output")
}
