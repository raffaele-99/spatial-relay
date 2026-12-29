# Digital latency test

[Spatial Timing](../Tools/LatencyProbe) is a development tool. The [release package](verification.md#release-package) does not include this tool.

Spatial Timing measures the delay between two Core Audio taps. One tap reads the signal from the test generator. The other tap reads the output of the Apple renderer.

The measurement does not include Bluetooth transmission or the acoustic path to the ear. To hear the spatial effect, do the [playback check](verification.md#playback-check).

## Test output

Use one of the two outputs. Spatial Timing does not change the default output or the volume.

| Output | Requirements |
| --- | --- |
| Virtual device | The Mac must have **BlackHole 2ch** at 48 kHz. Spatial Timing selects this device directly. |
| AirPods | The AirPods must be the default output at 48 kHz. The device name must contain `AirPods`. You can hear the test signal. |

## Procedure

1. In **Audio MIDI Setup**, make sure that the sample rate of the test output is 48 kHz.
2. In Terminal, go to the root of the repository.
3. To compile Spatial Timing without audio capture, enter this command.

   ```sh
   ./Scripts/check-latency.sh build
   ```

4. To measure the delay, enter one of the commands in the table.

   | Test | Command |
   | --- | --- |
   | Virtual device, 10 seconds | `./Scripts/check-latency.sh blackhole 10` |
   | Virtual device, 10 seconds with a 420 ms stall | `./Scripts/check-latency.sh blackhole 10 420` |
   | AirPods, 30 seconds | `./Scripts/check-latency.sh airpods 30` |

5. If macOS shows the system audio dialog for **Spatial Timing**, click **Allow**.
6. Wait for the test to stop.
7. Make sure that the last result is `PASS`.

The second argument sets the test time from 2 to 120 seconds. The optional third argument sets the time for one simulated stall of the playback worker. Use 0 for no stall or a value from 100 to 800 ms for a stall. The default is 0.

The script saves the result and error logs in `build/LatencyProbe/`. It does not save the audio.

If there is no signal, make sure that **Spatial Timing** has access to [system audio](https://support.apple.com/guide/mac-help/mchld6aa7d23/mac).

## Delay limits

Spatial Timing compares the two channels in groups of 128 frames. For each match, it subtracts the input timestamp from the output timestamp. The `median` and `p99` fields give the median and the 99th percentile of these delays.

| Quantity | Calculation |
| --- | --- |
| Output period in milliseconds | Number of frames in the output buffer ÷ 48 |
| Minimum margin | The larger of 60 ms and three output periods |
| Maximum permitted delay | Minimum margin + two output periods + 5 ms |
| Delay variation | Maximum measured delay − minimum measured delay |

All measured delays must be more than 0 ms. The variation must be 3 ms or less.

For example, a buffer of 512 frames at 48 kHz gives a period of approximately 10.67 ms. The maximum permitted delay for this test is approximately 86.33 ms.

## Continuity limits

| Field | Measurement in frames |
| --- | --- |
| `expired` | Input that the scheduler discarded |
| `skipped` | Input that has no output between two matches |
| `unmatched` | Output without a match in the input |
| `repeated` | Input that occurs more than one time in the output |
| `sign or silence errors` | Matched frames with a polarity error or incorrect silence |

Do not add `skipped` and `unmatched`. The two values can refer to the same interruption.

The start and end offsets must each be less than two frames in absolute value.

Without a stall, all five values in the table must be zero. The number of recoveries must also be zero.

For a stall test, use the larger of 256 frames and one output buffer as the tolerance.

| Quantity | Limit with a stall |
| --- | --- |
| Recoveries | 1 |
| Repeated frames | 0 |
| Expired frames | More than 0 |
| Absolute difference between the stall time and the playback time of the expired frames | Less than the minimum margin |
| Absolute difference between `skipped` and `expired` | ≤ tolerance |
| Absolute difference between `unmatched` and `expired` | ≤ tolerance |
| Sign or silence errors | ≤ tolerance |

## Other test errors

| Message | Cause |
| --- | --- |
| `Incomplete observation` | The renderer did not operate, the scheduler sent no frames, or the timing error was more than four output periods. |
| `Low correlation` | The matched frames do not include more than 50% of the shorter signal. |
| `Continuity check failed` | There was a signal interruption, a repeated frame, a signal error, or an incorrect start or end offset. |

## Installed app measurements

The [installed app test](verification.md#installed-app-test) gives these time intervals. PCM is the abbreviation for pulse-code modulation.

| Field | Interval |
| --- | --- |
| `scheduled host delay` | Time from capture to the scheduled presentation of the last audio block. This includes the output allowance. |
| `pending PCM` | Playback time of the audio in the capture buffer only. |
| `margin` | Time that the scheduler gives the renderer. Repeated delays can increase the margin by a maximum of 40 ms. |

The output allowance includes the device latency, the stream latency, and the safety offset. The sum of this allowance and the measured digital delay cannot give the acoustic delay.

[Verification](verification.md) · [Documentation](README.md)
