# Interface resources

These files are the build inputs used by the apps in this snapshot. Building an app does not require running a design generator.

| Folder | Used by |
| --- | --- |
| `gen/android`, `kit/android` | Gradle app sources and resources |
| `gen/apple`, `kit/apple` | iOS app and extension projects |
| `gen/windows`, `kit/windows` | Windows host and control panel |
| `gen/web`, `kit/web` | The remote served by both desktop hosts |
| `kit/test`, `kit/vectors.txt` | Android motion and timing tests |

The Mac app carries its own [Swift components](../mac/Sources/OscSyncPanel) and [host connection code](../mac/Sources/OscSyncShared). The corresponding iOS sources live here and in [apple](../apple). The two clients use different revisions. Keep each set with its client.

Osc Numerals is derived from Montserrat. Osc Sans is derived from Source Sans 3. See [font licenses](font/OFL.txt).
