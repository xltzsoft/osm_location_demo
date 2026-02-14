
import numpy as np
from scipy.io import wavfile
import sys
import matplotlib.pyplot as plt

def analyze_wav(file_path):
    print(f"Loading {file_path}...")
    try:
        samplerate, data = wavfile.read(file_path)
    except Exception as e:
        print(f"Error reading WAV file: {e}")
        return

    print(f"Sample Rate: {samplerate}")
    print(f"Duration: {len(data) / samplerate:.2f}s")
    
    # If stereo, take one channel
    if len(data.shape) > 1:
        data = data[:, 0]

    # Normalize data
    data = data.astype(np.float64)
    data = data / np.max(np.abs(data))

    # Thresholding (OOK/ASK usually has distinct On/Off)
    threshold = 0.2  # Adjustable based on noise level
    binary_signal = np.where(np.abs(data) > threshold, 1, 0)

    # Detect state changes
    # Pad with 0 to detect edges at the start/end
    padded_signal = np.concatenate(([0], binary_signal, [0]))
    edges = np.diff(padded_signal)
    
    # Rising edges (+1), Falling edges (-1)
    rising_indices = np.where(edges == 1)[0]
    falling_indices = np.where(edges == -1)[0]

    if len(rising_indices) == 0:
        print("No pulses detected.")
        return

    # Calculate High durations
    high_durations = falling_indices - rising_indices
    # Calculate Low durations (gap between detected pulses)
    # The gap after the i-th pulse is rising_indices[i+1] - falling_indices[i]
    low_durations = rising_indices[1:] - falling_indices[:-1]

    # Convert to microseconds
    high_durations_us = (high_durations / samplerate) * 1e6
    low_durations_us = (low_durations / samplerate) * 1e6

    print(f"\nDetected {len(high_durations)} pulses")
    
    # Statistical Analysis of High Pulses
    print("\n--- High Pulse Analysis (us) ---")
    print(f"Min: {np.min(high_durations_us):.1f}, Max: {np.max(high_durations_us):.1f}")
    hist, bins = np.histogram(high_durations_us, bins=50)
    # Find peaks in histogram to determine typical pulse widths
    peak_bins = []
    for i in range(1, len(hist)-1):
        if hist[i] > hist[i-1] and hist[i] > hist[i+1] and hist[i] > 10:
             center = (bins[i] + bins[i+1])/2
             peak_bins.append(center)
             print(f"Cluster found around ~{center:.1f} us (count: {hist[i]})")

    # Statistical Analysis of Low Pulses
    print("\n--- Low Pulse Analysis (us) ---")
    if len(low_durations_us) > 0:
        print(f"Min: {np.min(low_durations_us):.1f}, Max: {np.max(low_durations_us):.1f}")
        hist_low, bins_low = np.histogram(low_durations_us, bins='auto')
        for i in range(1, len(hist_low)-1):
            if hist_low[i] > hist_low[i-1] and hist_low[i] > hist_low[i+1] and hist_low[i] > 10:
                 center = (bins_low[i] + bins_low[i+1])/2
                 print(f"Cluster found around ~{center:.1f} us (count: {hist_low[i]})")

    # Thresholds
    short_limit = 700
    sync_threshold = 4000
    
    print("\n--- Decoding ---")
    bits = []
    packets = []
    
    for i in range(len(high_durations_us)):
        h = high_durations_us[i]
        l = low_durations_us[i] if i < len(low_durations_us) else 0
        
        # Classify Bit
        if h < short_limit:
            bits.append('0')
        else:
            bits.append('1')
            
        # Check for Sync/End of Packet
        if l > sync_threshold:
            packets.append( "".join(bits) )
            bits = []
            
    print("\n--- Standard Protocol Checks ---")
    
    # Check 1: Is Period Constant? (EV1527 style)
    # Period = High + Low
    # We need to handle the fact that we might have missed Short Lows if they are very fast, 
    # but our Low detection seemed consistent.
    
    periods = []
    for i in range(len(high_durations_us) - 1): # Skip last likely partial
        p = high_durations_us[i] + low_durations_us[i]
        periods.append(p)
        
    periods = np.array(periods)
    avg_period = np.mean(periods)
    std_period = np.std(periods)
    
    print(f"Average Period: {avg_period:.1f} us")
    print(f"Period Std Dev: {std_period:.1f} us")
    
    if std_period < 100:
        print(">> Period is STABLE. Consistent with EV1527/PT2262 variants.")
    else:
        print(">> Period is VARIABLE. Likely raw PWM or Pulse Distance Encoding (High varies, Low fixed).")
        
    print("\n--- Low Pulse Details ---")
    # Histogram for Lows
    hist_low, bins_low = np.histogram(low_durations_us, bins=20, range=(0, 2000))
    for i in range(len(hist_low)):
        if hist_low[i] > 10:
             center = (bins_low[i] + bins_low[i+1])/2
             print(f"Low Cluster around ~{center:.1f} us (count: {hist_low[i]})")

    # Re-evaluating Protocol based on High/Low combos
    # EV1527: 0 = 1T H + 3T L, 1 = 3T H + 1T L. Period 4T.
    # Our data: Highs 323, 1114. Lows < 100.
    # This implies Lows are NOT carrying information (fixed gap).
    # This excludes standard EV1527 (where Low varies).
    
    # Hypothesis: Manchester
    # 50 Pulses.
    # Pattern: 100101...
    # Manchester = 2 pulses per bit. 50 pulses = 25 bits.
    
    # Let's perform a stricter Manchester check
    # Iterate pairs.
    # 01 -> 0
    # 10 -> 1
    # Check consistency
    
    if len(packets) > 0:
        raw_bin = packets[-1] # Take the most frequent one or last one
        from collections import Counter
        counts = Counter(packets)
        raw_bin = counts.most_common(1)[0][0] # Get most common
        
        print(f"\nAnalyzing Most Common Packet: {raw_bin} (Len: {len(raw_bin)})")
        
        manchester_bits = []
        valid_manchester = True
        
        # Check even length
        if len(raw_bin) % 2 != 0:
            print("Packet length odd, possibly not perfect Manchester or includes Sync bit.")
        
        # Try pairing from index 0
        pairs = [raw_bin[i:i+2] for i in range(0, len(raw_bin) - (len(raw_bin)%2), 2)]
        decoded = ""
        for p in pairs:
            if p == "01":
                decoded += "0"
            elif p == "10":
                decoded += "1"
            else:
                decoded += "?"
                valid_manchester = False
        
        print(f"Manchester Attempt (01=0, 10=1): {decoded}")
        if valid_manchester:
             try:
                val = int(decoded, 2)
                print(f"Hex: {hex(val)}")
             except: pass

        # Try pairing from index 1 (skip first bit?)
        # Sometimes header is 1 bit.

    # Print Packets (Unique Counts)
    if bits: # Add last packet
        packets.append( "".join(bits) )
        
    from collections import Counter
    counts = Counter(packets)
    
    print("\n--- Decoded Packets (Unique) ---")
    for p, count in counts.items():
        if len(p) > 10: # Filter short noise
            try:
                hex_val = hex(int(p, 2))
                print(f"Count: {count} | Len: {len(p)} | Hex: {hex_val}")
                print(f"Bin: {p}")
            except:
                print(f"Count: {count} | Len: {len(p)} | Invalid")


if __name__ == "__main__":
    file_path = "SDRSharp_20260125_110044Z_433939000Hz_AF.wav"
    if len(sys.argv) > 1:
        file_path = sys.argv[1]
    analyze_wav(file_path)
