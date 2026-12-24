package com.example.pos_subterminal_app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Opens Google Maps navigation (preferring the Google Maps app, falling back
 * to the driving-directions HTTPS URL) and the system phone dialer without
 * requiring extra Flutter URL-launcher packages.
 */
class ExternalLinksChannel(
    private val context: Context
) : MethodChannel.MethodCallHandler {

    companion object {
        const val METHOD_CHANNEL = "com.example.pos_subterminal_app/external_links"
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "openGoogleMaps" -> {
                val url = call.argument<String>("url").orEmpty()
                val lat = call.argument<Double>("lat")
                val lng = call.argument<Double>("lng")
                val address = call.argument<String>("address")?.trim().orEmpty()
                result.success(openGoogleMaps(url, lat, lng, address))
            }
            "dialPhone" -> {
                val phone = call.argument<String>("phone").orEmpty().trim()
                result.success(dialPhone(phone))
            }
            else -> result.notImplemented()
        }
    }

    private fun openGoogleMaps(
        fallbackUrl: String,
        lat: Double?,
        lng: Double?,
        address: String
    ): Boolean {
        // 1. Prefer Google Maps native turn-by-turn navigation intent when possible.
        val navQuery = when {
            lat != null && lng != null -> "$lat,$lng"
            address.isNotEmpty() -> Uri.encode(address)
            else -> ""
        }
        if (navQuery.isNotEmpty()) {
            try {
                val mapsIntent = Intent(
                    Intent.ACTION_VIEW,
                    Uri.parse("google.navigation:q=$navQuery&mode=d")
                ).apply {
                    setPackage("com.google.android.apps.maps")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                context.startActivity(mapsIntent)
                return true
            } catch (_: ActivityNotFoundException) {
                // Fall through to generic HTTPS Google Maps URL.
            } catch (_: Exception) {
                // Fall through to generic HTTPS Google Maps URL.
            }
        }

        // 2. Fallback: open Google Maps directions HTTPS URL in default app/browser.
        if (fallbackUrl.isBlank()) return false
        return try {
            val webIntent = Intent(Intent.ACTION_VIEW, Uri.parse(fallbackUrl)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(webIntent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun dialPhone(phone: String): Boolean {
        if (phone.isEmpty()) return false
        return try {
            val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:${Uri.encode(phone)}")).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }
}
