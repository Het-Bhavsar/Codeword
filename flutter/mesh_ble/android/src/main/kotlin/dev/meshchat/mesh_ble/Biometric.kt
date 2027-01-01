package dev.meshchat.mesh_ble

import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.annotation.RequiresApi
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Keeps the PIN under a hardware key that works only right after a strong face
 * or fingerprint check. Adding another finger or face makes the key useless.
 */
@RequiresApi(30)
internal class Biometric(private val screen: Activity, private val file: File) {
    companion object {
        const val KEY = "mesh_biometric"

        fun available(context: Context) = Build.VERSION.SDK_INT >= 30 &&
            context.getSystemService(BiometricManager::class.java).canAuthenticate(BIOMETRIC_STRONG) ==
            BiometricManager.BIOMETRIC_SUCCESS

        fun clear(file: File) {
            file.delete()
            try {
                KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(KEY)
            } catch (_: GeneralSecurityException) {
                // Without the file the key opens nothing.
            }
        }
    }

    /** [done] gets what went wrong, or null. */
    fun save(pin: String, title: String, cancel: String, done: (String?) -> Unit) {
        clear(file)
        val cipher = try {
            val maker = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            maker.init(
                KeyGenParameterSpec.Builder(KEY, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .setUserAuthenticationRequired(true)
                    .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
                    .setInvalidatedByBiometricEnrollment(true)
                    .build()
            )
            Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, maker.generateKey()) }
        } catch (_: GeneralSecurityException) {
            return done("Failed")
        }
        ask(cipher, title, cancel, { done(it) }) {
            file.writeBytes(it.iv + it.doFinal(pin.toByteArray()))
            done(null)
        }
    }

    /** [done] gets the PIN, or null and what went wrong. */
    fun read(title: String, cancel: String, done: (String?, String?) -> Unit) {
        val (cipher, sealed) = try {
            val raw = file.readBytes()
            val key = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.getKey(KEY, null) as SecretKey
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, raw, 0, 12))
            c to raw.copyOfRange(12, raw.size)
        } catch (_: Exception) {
            // Gone, or a face or finger was added since.
            clear(file)
            return done(null, "Changed")
        }
        ask(cipher, title, cancel, { done(null, it) }) { done(String(it.doFinal(sealed)), null) }
    }

    private fun ask(cipher: Cipher, title: String, cancel: String, failed: (String) -> Unit, passed: (Cipher) -> Unit) {
        val run = screen.mainExecutor
        BiometricPrompt.Builder(screen)
            .setTitle(title)
            .setNegativeButton(cancel, run) { _, _ -> failed("Cancelled") }
            .setAllowedAuthenticators(BIOMETRIC_STRONG)
            .setConfirmationRequired(false)
            .build()
            .authenticate(
                BiometricPrompt.CryptoObject(cipher), CancellationSignal(), run,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                        try {
                            passed(r.cryptoObject!!.cipher!!)
                        } catch (_: GeneralSecurityException) {
                            failed("Failed")
                        } catch (_: IOException) {
                            failed("Failed")
                        }
                    }

                    override fun onAuthenticationError(code: Int, text: CharSequence) = failed(
                        if (code == BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT ||
                            code == BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT
                        ) "TooMany" else "Cancelled"
                    )
                },
            )
    }
}
