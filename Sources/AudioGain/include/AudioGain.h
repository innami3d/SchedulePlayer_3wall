#pragma once
#include <MediaToolbox/MTAudioProcessingTap.h>

MTAudioProcessingTapRef _Nullable GBCreateGainTap(float gain) CF_RETURNS_RETAINED;
void GBSetGain(MTAudioProcessingTapRef _Nonnull tap, float gain);
