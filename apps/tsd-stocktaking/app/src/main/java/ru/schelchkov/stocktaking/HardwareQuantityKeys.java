package ru.schelchkov.stocktaking;

import android.text.Editable;
import android.view.KeyEvent;
import android.widget.EditText;

/** Physical numeric keys do not depend on the focused button or Num Lock. */
final class HardwareQuantityKeys {
    private HardwareQuantityKeys() {}

    static boolean dispatch(KeyEvent event, EditText input, boolean editable) {
        if (event.isCtrlPressed() || event.isMetaPressed()) return false;
        int code = event.getKeyCode();
        String text = text(event);
        boolean backspace = code == KeyEvent.KEYCODE_DEL;
        boolean delete = code == KeyEvent.KEYCODE_FORWARD_DEL;
        if (text == null && !backspace && !delete) return false;
        if (!editable || input == null) return true;
        if (event.getAction() != KeyEvent.ACTION_DOWN && event.getAction() != KeyEvent.ACTION_MULTIPLE) return true;

        Editable value = input.getText();
        int first = input.getSelectionStart(), last = input.getSelectionEnd();
        if (first < 0 || last < 0) first = last = value.length();
        int start = Math.min(first, last), end = Math.max(first, last);
        input.requestFocus();
        if (text != null) {
            value.replace(start, end, text);
            input.setSelection(start + text.length());
        } else if (start != end) {
            value.delete(start, end); input.setSelection(start);
        } else if (backspace && start > 0) {
            value.delete(start - 1, start); input.setSelection(start - 1);
        } else if (delete && start < value.length()) {
            value.delete(start, start + 1); input.setSelection(start);
        }
        return true;
    }

    private static String text(KeyEvent event) {
        if (event.getAction() == KeyEvent.ACTION_MULTIPLE) {
            String value = event.getCharacters();
            return value != null && value.matches("[0-9.,]+") ? value : null;
        }
        int code = event.getKeyCode();
        if (code >= KeyEvent.KEYCODE_0 && code <= KeyEvent.KEYCODE_9)
            return Integer.toString(code - KeyEvent.KEYCODE_0);
        if (code >= KeyEvent.KEYCODE_NUMPAD_0 && code <= KeyEvent.KEYCODE_NUMPAD_9)
            return Integer.toString(code - KeyEvent.KEYCODE_NUMPAD_0);
        if (code == KeyEvent.KEYCODE_PERIOD || code == KeyEvent.KEYCODE_NUMPAD_DOT) return ".";
        if (code == KeyEvent.KEYCODE_COMMA || code == KeyEvent.KEYCODE_NUMPAD_COMMA) return ",";
        int character = event.getUnicodeChar();
        if (character == '.' || character == ',') return Character.toString((char) character);
        int digit = Character.digit(character, 10);
        if (digit < 0) digit = Character.digit(event.getNumber(), 10);
        return digit >= 0 ? Integer.toString(digit) : null;
    }
}
