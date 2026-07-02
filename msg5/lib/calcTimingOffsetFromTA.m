function taAdvanceSamples = calcTimingOffsetFromTA(taCmd, detFs)
% calcTimingOffsetFromTA  Convert RAR Timing Advance Command to sample advance.
%
%   taAdvanceSamples = calcTimingOffsetFromTA(taCmd, detFs)
%
%   Per 3GPP TS 36.213 Section 4.2.3:
%       NTA = taCmd * 16  (in units of Ts = 1/30.72e6 s)
%
%   The UE advances its uplink transmission by NTA * Ts seconds ahead of the
%   nominal subframe boundary. At the receiver, Msg3 therefore arrives
%   taAdvanceSamples earlier than the nominal start sample computed from the
%   Msg1 anchor + delay.
%
%   Inputs
%     taCmd  - 11-bit TA Command field from RAR (integer 0-1282)
%     detFs  - detection / demodulation sampling rate in Hz (e.g. 15.36e6)
%
%   Output
%     taAdvanceSamples - samples (at detFs) by which Msg3 arrives earlier
%                        than the nominal timing estimate; subtract from
%                        the nominal start sample to get the TA-corrected
%                        Msg3 search centre.

LTE_FUNDAMENTAL_FS = 30.72e6;  % Ts = 1/30.72e6 s per 3GPP 36.211
taAdvanceSamples = round(taCmd * 16 * detFs / LTE_FUNDAMENTAL_FS);
end
