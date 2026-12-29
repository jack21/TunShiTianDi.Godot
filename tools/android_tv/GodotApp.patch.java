
	/**
	 * Android TV remotes usually report themselves as gamepads as well. Godot then looks up their
	 * keys in the gamepad table, which has no entry for the OK key, and it is dropped.
	 * Send the remote's OK, Back and Menu keys to the game as keyboard keys instead.
	 */
	@Override
	public boolean dispatchKeyEvent(android.view.KeyEvent event) {
		int key;
		switch (event.getKeyCode()) {
			case android.view.KeyEvent.KEYCODE_DPAD_CENTER:
				key = android.view.KeyEvent.KEYCODE_ENTER;
				break;
			case android.view.KeyEvent.KEYCODE_BACK:
			case android.view.KeyEvent.KEYCODE_MENU:
				key = android.view.KeyEvent.KEYCODE_ESCAPE;
				break;
			default:
				return super.dispatchKeyEvent(event);
		}
		return super.dispatchKeyEvent(new android.view.KeyEvent(event.getDownTime(), event.getEventTime(),
				event.getAction(), key, event.getRepeatCount(), event.getMetaState(), event.getDeviceId(),
				event.getScanCode(), event.getFlags(),
				android.view.InputDevice.SOURCE_KEYBOARD | android.view.InputDevice.SOURCE_DPAD));
	}
}
