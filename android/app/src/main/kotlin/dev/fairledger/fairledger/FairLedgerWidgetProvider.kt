package dev.fairledger.fairledger

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * Native Android AppWidget displaying FairLedger's privacy-aware balance
 * summary (`fl_summary_text`) and launching `fairledger://quick-add` on tap.
 */
class FairLedgerWidgetProvider : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val summary = widgetData.getString("fl_summary_text", "Tap Quick Add to split")
            ?: "Tap Quick Add to split"
        val defaultGroupId = widgetData.getString("fl_default_group_id", null)
        val launchUri = if (!defaultGroupId.isNullOrBlank()) {
            Uri.parse("fairledger://quick-add?groupId=${Uri.encode(defaultGroupId)}")
        } else {
            Uri.parse("fairledger://quick-add")
        }

        for (appWidgetId in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.fairledger_widget).apply {
                setTextViewText(R.id.fairledger_widget_summary, summary)
                val quickAddIntent = HomeWidgetLaunchIntent.getActivity(
                    context,
                    MainActivity::class.java,
                    launchUri,
                )
                setOnClickPendingIntent(R.id.fairledger_widget_root, quickAddIntent)
                setOnClickPendingIntent(R.id.fairledger_widget_cta, quickAddIntent)
            }
            appWidgetManager.updateAppWidget(appWidgetId, views)
        }
    }
}
