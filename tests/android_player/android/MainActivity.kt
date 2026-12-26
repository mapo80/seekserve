package org.seekserve.playerlab

import android.os.Debug
import android.os.SystemClock
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.File
import android.util.Log
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val run = intent.getStringExtra("run")?.replace(Regex("[^A-Za-z0-9_.-]"), "_") ?: "test"
        MethodChannel(engine.dartExecutor.binaryMessenger, "org.seekserve.playerlab").setMethodCallHandler { call, result ->
            when (call.method) {
                "plan" -> result.success(mapOf(
                    "url" to intent.getStringExtra("url"),
                    "mode" to intent.getStringExtra("mode"),
                    "options" to intent.getStringExtra("options"),
                    "diagnostics" to intent.getBooleanExtra("diagnostics", false),
                    "seeks" to intent.getStringExtra("seeks"),
                    "lead" to intent.getIntExtra("lead", 2500),
                    "delay" to intent.getIntExtra("delay", 3000),
                    "interval" to intent.getIntExtra("interval", 2000),
                    "cycles" to intent.getIntExtra("cycles", 1),
                    "start" to intent.getIntExtra("start", 0)
                ))
                "mark" -> {
                    val ns = System.nanoTime()
                    val elapsed = SystemClock.elapsedRealtimeNanos()
                    val event = call.arguments.toString()
                    val sample = if (event.startsWith("CYCLE_CLOSE ")) {
                        val runtime = Runtime.getRuntime()
                        val javaBytes = runtime.totalMemory() - runtime.freeMemory()
                        val nativeBytes = Debug.getNativeHeapAllocatedSize()
                        val artGcBefore = artCount()
                        val scanStart = System.nanoTime()
                        val entries = File("/proc/self/fd").list()
                        val fds = entries?.size ?: -1
                        val tally = FdTally()
                        if (entries != null) {
                            for (entry in entries) {
                                try {
                                    tally.record(Os.readlink("/proc/self/fd/$entry"))
                                } catch (e: ErrnoException) {
                                    // A descriptor may close between listing and readlink.
                                    tally.inaccessible(gone = e.errno == OsConstants.ENOENT)
                                } catch (_: SecurityException) {
                                    tally.inaccessible(gone = false)
                                }
                            }
                        }
                        val scanNs = System.nanoTime() - scanStart
                        val artGcAfter = artCount()
                        val threads = File("/proc/self/task").list()?.size ?: -1
                        if (fds < 0 || threads < 0) {
                            Log.e("SsPlayerLab", "ns=$ns elapsedNs=$elapsed run=$run event=ERROR reason=procfs")
                        }
                        " javaBytes=$javaBytes nativeBytes=$nativeBytes fds=$fds threads=$threads gc=false" +
                            " artGcBefore=$artGcBefore artGcAfter=$artGcAfter fdScanNs=$scanNs" +
                            tally.summary()
                    } else ""
                    Log.i("SsPlayerLab", "ns=$ns elapsedNs=$elapsed run=$run event=$event$sample")
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun artCount(): Long =
        Debug.getRuntimeStat("art.gc.gc-count")?.toLongOrNull() ?: -1L
}

// No descriptor numbers or targets survive record(). Keep the wire names
// explicit even in an APK shrunk by R8. Never infer ownership from a name.
internal class FdTally {
    private enum class Kind(val key: String) {
        Socket("fdSocket"), Pipe("fdPipe"), Fence("fdFence"), Dmabuf("fdDmabuf"),
        Gpu("fdGpu"), Emulator("fdEmulator"), Video("fdVideo"), Ashmem("fdAshmem"),
        Memfd("fdMemfd"), Binder("fdBinder"), Eventfd("fdEventfd"), Epoll("fdEpoll"),
        Anon("fdAnon"), Device("fdDevice"), File("fdFile"), Other("fdOther"),
        Gone("fdGone"), Unreadable("fdUnreadable")
    }

    private val counts = IntArray(Kind.entries.size)

    fun inaccessible(gone: Boolean) {
        counts[if (gone) Kind.Gone.ordinal else Kind.Unreadable.ordinal]++
    }

    fun record(target: String) {
        val kind = when {
            target.startsWith("socket:") -> Kind.Socket
            target.startsWith("pipe:") -> Kind.Pipe
            target == "anon_inode:[eventfd]" -> Kind.Eventfd
            target == "anon_inode:[eventpoll]" -> Kind.Epoll
            target == "anon_inode:sync_file" || target == "anon_inode:[sync_file]" ->
                Kind.Fence
            target.startsWith("/dmabuf:") || target.startsWith("anon_inode:dmabuf") ||
                target.startsWith("anon_inode:[dmabuf]") -> Kind.Dmabuf
            target.startsWith("/dev/dri/") || target.startsWith("/dev/kgsl") ||
                target.startsWith("/dev/mali") -> Kind.Gpu
            target.startsWith("/dev/goldfish") || target.startsWith("/dev/qemu") ->
                Kind.Emulator
            target.startsWith("/dev/video") || target.startsWith("/dev/codec") -> Kind.Video
            target.startsWith("/dev/ashmem") -> Kind.Ashmem
            target.startsWith("/memfd:") || target.startsWith("memfd:") -> Kind.Memfd
            target == "/dev/binder" || target == "/dev/hwbinder" ||
                target == "/dev/vndbinder" || target.startsWith("/dev/binderfs/") ->
                Kind.Binder
            target.startsWith("anon_inode:") -> Kind.Anon
            target.startsWith("/dev/") -> Kind.Device
            target.startsWith("/") -> Kind.File
            else -> Kind.Other
        }
        counts[kind.ordinal]++
    }

    fun summary(): String = buildString {
        for (kind in Kind.entries) {
            append(' ').append(kind.key).append('=').append(counts[kind.ordinal])
        }
    }
}
