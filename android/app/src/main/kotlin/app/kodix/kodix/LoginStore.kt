package app.kodix.kodix

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Server passwords, encrypted with a key that never leaves this device's Android Keystore. */
class LoginStore(context: Context) {
    private val prefs = context.getSharedPreferences("logins", Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build(),
            )
            generateKey()
        }
    }

    /**
     * Kept for this folder, and as the server's usual sign-in unless another
     * user already holds that place.
     */
    @Synchronized
    fun save(server: String, share: String, login: Login): Boolean {
        val usual = read(server)
        val usualToo = usual == null || usual.user.equals(login.user, ignoreCase = true)
        return store("$server/$share", login) && (!usualToo || store(server, login))
    }

    /** Web folders have one sign-in per server, under a name of their own ("web:host"). */
    @Synchronized
    fun saveWebLogin(name: String, login: Login): Boolean = store(name, login)

    fun webLogin(name: String): Login? = read(name)

    fun loginFor(server: String, share: String): Login? = read("$server/$share") ?: read(server)

    private fun store(name: String, login: Login): Boolean = try {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val text = JSONObject().put("user", login.user).put("password", login.password).toString()
        val sealed = cipher.iv + cipher.doFinal(text.toByteArray())
        prefs.edit().putString(name.lowercase(), Base64.encodeToString(sealed, Base64.NO_WRAP)).commit()
    } catch (_: Exception) {
        false
    }

    @Synchronized
    private fun read(server: String): Login? = try {
        prefs.getString(server.lowercase(), null)?.let {
            val sealed = Base64.decode(it, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, 12))
            val o = JSONObject(String(cipher.doFinal(sealed, 12, sealed.size - 12)))
            Login(o.getString("user"), o.getString("password"))
        }
    } catch (_: Exception) {
        null
    }

    fun users(): Map<String, String> = prefs.all.keys.filter { '/' !in it }.mapNotNull { s -> read(s)?.let { s to it.user } }.toMap()

    fun forget(server: String) {
        val name = server.lowercase()
        val edit = prefs.edit().remove(name)
        for (key in prefs.all.keys.filter { it.startsWith("$name/") }) edit.remove(key)
        edit.apply()
    }

    private companion object {
        const val ALIAS = "kodix-logins"
    }
}
