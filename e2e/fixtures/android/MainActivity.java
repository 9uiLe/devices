package local.devices.e2e.fixture;

import android.app.Activity;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

public final class MainActivity extends Activity {
    private int count;

    @Override
    public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setGravity(Gravity.CENTER);

        TextView status = new TextView(this);
        status.setTextSize(24);
        status.setText("Build " + BuildVariant.NAME + " ready");

        Button advance = new Button(this);
        advance.setText("Advance");
        advance.setAllCaps(false);
        advance.setOnClickListener(view -> {
            count++;
            status.setText("Build " + BuildVariant.NAME + " count " + count);
        });
        column.addView(status);
        column.addView(advance);
        setContentView(column);
    }
}
