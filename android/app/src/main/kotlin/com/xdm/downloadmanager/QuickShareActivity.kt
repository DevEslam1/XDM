package com.xdm.downloadmanager

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast

/**
 * Lightweight translucent dialog overlay triggered via Android Share Sheet
 * ("XDM Quick Download"). Lets users start or customize a download without
 * leaving Chrome, YouTube, or Telegram.
 */
class QuickShareActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val sharedText = intent?.getStringExtra(Intent.EXTRA_TEXT)?.trim().orEmpty()
        val extractedUrl = extractFirstUrl(sharedText) ?: sharedText

        if (extractedUrl.isEmpty()) {
            Toast.makeText(this, "No downloadable link found", Toast.LENGTH_SHORT).show()
            finish()
            return
        }

        val density = resources.displayMetrics.density
        val pad = (20 * density).toInt()

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, (12 * density).toInt(), pad, (4 * density).toInt())
        }

        val subtitle = TextView(this).apply {
            text = "Queue directly in XDM or open full options (quality, folder, headers)."
            textSize = 12.5f
            setPadding(0, 0, 0, (10 * density).toInt())
        }

        val urlInput = EditText(this).apply {
            setText(extractedUrl)
            hint = "https://... or magnet:?xt=..."
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            maxLines = 3
        }

        container.addView(subtitle)
        container.addView(urlInput)

        val dialog = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle("XDM Quick Download")
            .setView(container)
            .setPositiveButton("Download Now") { _, _ ->
                val target = urlInput.text?.toString()?.trim().orEmpty()
                if (target.isNotEmpty()) {
                    forwardToMain("dmx://quick_add?url=${Uri.encode(target)}")
                }
                finish()
            }
            .setNeutralButton("Full Options") { _, _ ->
                val target = urlInput.text?.toString()?.trim().orEmpty()
                if (target.isNotEmpty()) {
                    forwardToMain("dmx://add?url=${Uri.encode(target)}")
                }
                finish()
            }
            .setNegativeButton("Cancel") { _, _ ->
                finish()
            }
            .setOnCancelListener { finish() }
            .create()

        dialog.window?.setGravity(Gravity.BOTTOM)
        dialog.show()
    }

    private fun forwardToMain(deepLink: String) {
        val mainIntent = Intent(Intent.ACTION_VIEW, Uri.parse(deepLink), this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        startActivity(mainIntent)
    }

    companion object {
        private val URL_REGEX = Regex(
            """((?:https?://|magnet:\?xt=)[^\s"'<>]+)""",
            RegexOption.IGNORE_CASE
        )

        fun extractFirstUrl(raw: String): String? {
            if (raw.isEmpty()) return null
            return URL_REGEX.find(raw)?.groupValues?.getOrNull(1)
        }
    }
}
