package com.example.kuber_flutter_mobile_app

import android.content.Intent
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.util.regex.Pattern

class PaymentNotificationListener : NotificationListenerService() {

    private val paymentPackages = setOf(
        "com.google.android.apps.nbu.paisa.user", // Google Pay
        "com.phonepe.app",                        // PhonePe
        "net.one97.paytm",                        // Paytm
        "in.org.npci.upiapp",                     // BHIM
        "in.amazon.mShop.android.shopping"        // Amazon Pay
    )

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        sbn ?: return
        val pkg = sbn.packageName ?: return
        val extras = sbn.notification?.extras ?: return
        val title = extras.getString("android.title") ?: ""
        val text = extras.getCharSequence("android.text")?.toString() ?: ""
        val combined = "$title $text"

        // Match debit / paid notifications from UPI apps or bank SMS/app alerts
        val isPaymentApp = paymentPackages.contains(pkg)
        val hasDebitKeyword = combined.contains("paid", ignoreCase = true) ||
                combined.contains("debited", ignoreCase = true) ||
                combined.contains("sent", ignoreCase = true)

        if (!isPaymentApp && !hasDebitKeyword) return

        val amount = extractAmount(combined)
        if (amount > 0.0) {
            val intent = Intent("com.kuber.app.PAYMENT_DETECTED").apply {
                setPackage(packageName)
                putExtra("amount", amount)
                putExtra("merchant", title.ifEmpty { "UPI Payment" })
                putExtra("rawText", text)
            }
            sendBroadcast(intent)
        }
    }

    private fun extractAmount(message: String): Double {
    // Matches ₹500, Rs. 1,250.50, INR 450
    val regex = Pattern.compile("""(?:₹|Rs\.?|INR)\s*([0-9,]+(?:\.[0-9]{1,2})?)""", Pattern.CASE_INSENSITIVE)
    val matcher = regex.matcher(message)
    if (matcher.find()) {
        val clean = matcher.group(1)?.replace(",", "") ?: return 0.0
        return clean.toDoubleOrNull() ?: 0.0
    }
    return 0.0
}
}
