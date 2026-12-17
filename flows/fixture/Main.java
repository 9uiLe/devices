package local.devices.flowlab;
import android.app.Activity;
import android.graphics.Color;
import android.os.Bundle;
import android.widget.Button;
public class Main extends Activity {
    public void onCreate(Bundle saved) {
        super.onCreate(saved);
        Button b = new Button(this);
        b.setId(R.id.advance);
        b.setAllCaps(false);
        b.setTextSize(42);
        b.setText("Ready");
        b.setTextColor(Color.WHITE);
        b.setBackgroundColor(Color.RED);
        b.setOnClickListener(view -> {
            boolean first = b.getText().toString().equals("Ready");
            b.setText(first ? "Done" : "Finish");
            b.setBackgroundColor(first ? Color.GREEN : Color.BLUE);
        });
        setContentView(b);
    }
}
