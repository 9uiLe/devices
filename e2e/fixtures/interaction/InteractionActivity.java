package local.devices.e2e.interaction;

import android.app.Activity;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

public final class InteractionActivity extends Activity {
    @Override
    public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING);

        FrameLayout page = new FrameLayout(this);
        page.setFocusableInTouchMode(true);
        TextView status = label("Fixture ready");
        TextView animationStatus = label("");
        Button button = new Button(this);
        button.setText("Tap me");
        button.setAllCaps(false);
        button.setOnClickListener(view -> {
            status.setText("Tap received");
            animate(animationStatus);
        });
        EditText field = new EditText(this);
        field.setHint("Fixture text");
        field.setSingleLine(true);
        field.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        field.setOnFocusChangeListener((view, focused) -> {
            if (focused) status.setText("Text focused");
        });
        TextView scrollStatus = label("Swipe here");
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(0xffced9ea);
        scroll.setOnScrollChangeListener((view, x, y, oldX, oldY) -> {
            if (y > dp(30)) scrollStatus.setText("Swipe received");
        });
        LinearLayout rows = new LinearLayout(this);
        rows.setOrientation(LinearLayout.VERTICAL);
        for (int index = 1; index <= 20; index++) {
            rows.addView(label("Row " + index), new LinearLayout.LayoutParams(-1, dp(50)));
        }
        scroll.addView(rows);
        setContentView(page);
        page.requestFocus();
        page.post(() -> {
            place(page, status, 0.18, dp(44));
            place(page, button, 0.28, dp(48));
            place(page, field, 0.40, dp(50));
            place(page, scrollStatus, 0.50, dp(40));
            place(page, scroll, 0.70, (int) (page.getHeight() * 0.32));
            place(page, animationStatus, 0.91, dp(44));
        });
    }

    private void animate(TextView status) {
        for (int frame = 1; frame <= 12; frame++) {
            final int step = frame;
            status.postDelayed(() -> {
                status.setBackgroundColor(step % 2 == 0 ? 0xff628ee8 : 0xffffd54f);
                status.setText(step == 12 ? "Animation complete" : "Frame " + step);
            }, frame * 250L);
        }
    }

    private TextView label(String value) {
        TextView label = new TextView(this);
        label.setText(value);
        label.setGravity(Gravity.CENTER);
        label.setTextSize(18);
        return label;
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private void place(FrameLayout page, View view, double centerY, int height) {
        FrameLayout.LayoutParams layout = new FrameLayout.LayoutParams(
                (int) (page.getWidth() * 0.7), height, Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        layout.topMargin = (int) (page.getHeight() * centerY) - height / 2;
        page.addView(view, layout);
    }
}
