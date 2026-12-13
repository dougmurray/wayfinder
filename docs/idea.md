# Basic iOS (iPhone) app idea

An iPhone iOS app for hiking that helps in plotting where you have been. Its main feature is that it tracks and plots on a map where the hiker has been, *all based on the iPhone's IMUs (no GPS)*. The map it plots on should be stored locally on the iPhone, and should have been downloaded from the internet only when the Start button is pressed.

The reason for not using GPS is to save battery life. The less battery usage the better. Also some places will not have GPS access throughout the area.

Features it should have:
- compass (with a nice octahedron graphic) that shows magnetic North
- stopwatch for how long the hiker was hiking
- sunrise and sunset times based on the current location
- start/stop button for when the tracking should start of stop
  - when start is pressed
    - app gets the exact GPS location where person is (this is the only time GPS is enabled)
    - app pulls a map of the surrounding area where the person is, within a 20 or 15 mile radius
    - after all the above app starts tracking the person via iPhone's IMUs only (no internet or GPS usage)
    - gathers the data for the sunrise and sunset times of the area
    - starts stopwatch
  - when the stop is pressed
    - app stops tracking the person
    - stops stopwatch

## The look of the app
I'd like a simple pixel art style design, with few colors. Maybe I'll use Claude Design to really refine the look.
