package app.kodix.kodix

import android.net.Uri
import android.content.Intent
import android.os.Build
import android.os.StatFs
import androidx.core.content.FileProvider
import com.hierynomus.mserref.NtStatus
import com.hierynomus.mssmb2.SMBApiException
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.BinaryCodec
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val workers = Executors.newCachedThreadPool()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val logins = LoginStore(applicationContext)
        val shares = SmbShares(logins::loginFor)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val queue = messenger.makeBackgroundTaskQueue()

        MethodChannel(messenger, "kodix/smb", StandardMethodCodec.INSTANCE, queue).setMethodCallHandler { call, result ->
            workers.execute {
                try {
                    result.success(answer(call, shares, logins))
                } catch (e: Exception) {
                    result.error(errorCode(e).toString(), e.toString(), null)
                }
            }
        }

        val screen = ScreenRate(this)
        MethodChannel(messenger, "kodix/device").setMethodCallHandler { call, result ->
            when (call.method) {
                "openWeb" -> result.success(
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String)))
                        true
                    } catch (e: Exception) {
                        false
                    },
                )
                "storages" -> result.success(storages(applicationContext))
                "freeBytes" -> result.success(StatFs(call.arguments as String).availableBytes)
                "keepDownloading" -> {
                    try {
                        DownloadService.start(applicationContext, call.arguments as String)
                        result.success(null)
                    } catch (e: Exception) {
                        // Android refuses while the app is not in view.
                        result.error("keepDownloading", e.toString(), null)
                    }
                }
                "doneDownloading" -> {
                    DownloadService.stop(applicationContext)
                    result.success(null)
                }
                "matchScreen" -> result.success(screen.match(call.arguments as Double))
                "releaseScreen" -> {
                    screen.release()
                    result.success(null)
                }
                "is64Bit" -> result.success(Build.SUPPORTED_ABIS.firstOrNull() == "arm64-v8a")
                "install" -> workers.execute {
                    try {
                        val apk = File(cacheDir, "kodix-update/Kodix.apk")
                        File(call.arguments as String).copyTo(apk, overwrite = true)
                        runOnUiThread {
                            try {
                                install(apk)
                                result.success(null)
                            } catch (e: Exception) {
                                result.error("install", e.toString(), null)
                            }
                        }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("install", e.toString(), null) }
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Film data takes its own channel: raw bytes, handed over without extra copies.
        BasicMessageChannel(messenger, "kodix/smb/read", BinaryCodec.INSTANCE, queue).setMessageHandler { message, reply ->
            val ask = message!!.order(ByteOrder.LITTLE_ENDIAN)
            val id = ask.int
            val count = ask.int
            val offset = ask.long
            workers.execute {
                val data = ByteBuffer.allocateDirect(count)
                try {
                    shares.read(id, offset, data)
                    reply.reply(data)
                } catch (_: Exception) {
                    reply.reply(null)
                }
            }
        }
    }

    /** [apk] lies in the one folder that res/xml/updates.xml opens to the installer. Android itself asks the viewer, and refuses packages signed by anybody else. */
    private fun install(apk: File) {
        val uri = FileProvider.getUriForFile(this, "$packageName.updates", apk)
        startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
        )
    }

    private fun answer(call: MethodCall, shares: SmbShares, logins: LoginStore): Any? {
        val path = call.argument<String>("path") ?: ""
        val user = call.argument<String>("user")
        val login = user?.let { Login(it, call.argument<String>("password") ?: "") }
        return when (call.method) {
            "connect" -> shares.connect(path, login).let { 0 }
            "list" -> shares.list(path).let { all ->
                mapOf("folders" to all.filter { it.isFolder }.map { it.name }, "files" to all.filter { !it.isFolder }.map { it.name })
            }
            "facts" -> shares.facts(path).let { listOf(it.first, it.second) }
            "makeFolder" -> shares.makeFolder(path).let { null }
            "write" -> shares.write(path, call.argument<ByteArray>("bytes")!!).let { null }
            "open" -> shares.open(path).let { listOf(it.first, it.second) }
            "close" -> shares.close(call.argument<Int>("id")!!).let { null }
            "save" -> SmbPath.parse(path).let { logins.save(it.server, it.share, login!!) }.also { shares.loginsChanged() }
            "webLogin" -> logins.webLogin(call.argument<String>("server")!!)?.let { listOf(it.user, it.password) }
            "saveWebLogin" -> logins.saveWebLogin(call.argument<String>("server")!!, login!!)
            "shares" -> shares.shareNames(call.argument<String>("server")!!, login)
            "users" -> logins.users()
            "forget" -> call.argument<String>("server")!!.let {
                logins.forget(it)
                shares.forget(it)
                null
            }
            else -> throw UnsupportedOperationException(call.method)
        }
    }
}

/** The matching Windows error number, so both platforms share one set of messages. */
internal fun errorCode(e: Throwable): Int {
    if (e is Refused) return 1326
    val api = generateSequence(e) { it.cause }.filterIsInstance<SMBApiException>().firstOrNull() ?: return 53
    return when (api.status) {
        NtStatus.STATUS_LOGON_FAILURE -> 1326
        NtStatus.STATUS_ACCESS_DENIED -> 5
        NtStatus.STATUS_BAD_NETWORK_NAME -> 67
        NtStatus.STATUS_OBJECT_NAME_NOT_FOUND, NtStatus.STATUS_OBJECT_PATH_NOT_FOUND, NtStatus.STATUS_NOT_A_DIRECTORY -> 2
        else -> if (api.statusCode == 0xC00000A2L) 19 else if (api.message.orEmpty().contains("ACCOUNT") || api.message.orEmpty().contains("PASSWORD")) 1331 else 59
    }
}
