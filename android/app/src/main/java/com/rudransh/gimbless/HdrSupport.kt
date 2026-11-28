package com.rudransh.gimbless

import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.params.DynamicRangeProfiles
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build

/**
 * 10-bit HLG HDR needs every link of the chain: the front camera must output HLG10, and an HEVC
 * encoder must take GPU-rendered 10-bit input (FEATURE_HdrEditing, Android 13+). The GL side
 * (1010102 EGL config, BT.2020 HLG colour space, GL_EXT_YUV_target) is checked when the GL
 * context is created. If any link is missing the app records 8-bit SDR instead.
 */
object HdrSupport {
    fun camera(chars: CameraCharacteristics): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return false
        val caps = chars.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: return false
        if (CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_DYNAMIC_RANGE_TEN_BIT !in caps) return false
        val profiles = chars.get(CameraCharacteristics.REQUEST_AVAILABLE_DYNAMIC_RANGE_PROFILES) ?: return false
        return DynamicRangeProfiles.HLG10 in profiles.supportedProfiles
    }

    /** Name of an HEVC encoder that can do Main10 from a 10-bit GPU surface, or null. */
    fun encoder(width: Int, height: Int): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        val mime = MediaFormat.MIMETYPE_VIDEO_HEVC
        return MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.firstOrNull { info ->
            if (!info.isEncoder || info.supportedTypes.none { it.equals(mime, true) }) return@firstOrNull false
            val caps = info.getCapabilitiesForType(mime)
            caps.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_HdrEditing) &&
                caps.profileLevels.any { it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 } &&
                caps.videoCapabilities?.isSizeSupported(width, height) == true
        }?.name
    }
}
