//! roman380/MfEsDecode'un birebir portu — kanıtlanmış çalışan kalıp.

#[cfg(windows)]
use windows::Win32::Media::MediaFoundation::*;

#[cfg(windows)]
fn main() {
    let path = std::env::args()
        .nth(1)
        .unwrap_or_else(|| "ref2-h264.bin".into());
    let codec_arg = std::env::args().nth(2).unwrap_or_else(|| "h264".into());
    let data = std::fs::read(&path).expect("dosya");
    println!("input: {} byte", data.len());

    if codec_arg == "h264attrs" {
        // H264 decoder'in available output type'i hangi attribute'lari tasiyor —
        // HEVC handmade type'i birebir ayni setle kurmak icin
        use windows::Win32::Media::MediaFoundation::*;
        unsafe {
            let _ = windows::Win32::System::Com::CoInitializeEx(
                None,
                windows::Win32::System::Com::COINIT_MULTITHREADED,
            );
            let _ = MFStartup(MF_VERSION, MFSTARTUP_FULL);
            let transform: IMFTransform = windows::Win32::System::Com::CoCreateInstance(
                &CLSID_MSH264DecoderMFT,
                None,
                windows::Win32::System::Com::CLSCTX_INPROC_SERVER,
            )
            .expect("clsid");
            let it = MFCreateMediaType().unwrap();
            it.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video).unwrap();
            it.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_H264_ES).unwrap();
            transform.SetInputType(0, &it, 0).unwrap();
            if let Ok(ot) = transform.GetOutputAvailableType(0, 0) {
                let count = ot.GetCount().unwrap_or(0);
                println!("h264 output available type attrs={count}");
                for i in 0..count {
                    let mut guid = windows::core::GUID::default();
                    if ot.GetItemByIndex(i, &mut guid, None).is_ok() {
                        println!("  attr {i}: {:?}", guid);
                    }
                }
            }
        }
        return;
    }
    if codec_arg == "replaybig" {
        // devasa baslangic timestamp — production capture_ts_ns/100 benzeri
        let decoder = riflo_host_win::MftDecoder::with_codec_sized(
            riflo_host_win::DecodeCodec::H264,
            640,
            480,
        )
        .expect("dec");
        let mut pos = 0usize;
        let mut idx = 0usize;
        let mut total = 0usize;
        let base: i64 = 17_000_000_000_000_000; // ~1.7e16 hns — production capture_ts/100 boyutu
        while pos + 6 <= data.len() {
            let len = u32::from_be_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]])
                as usize;
            pos += 6;
            if pos + len > data.len() {
                break;
            }
            let au = &data[pos..pos + len];
            pos += len;
            match decoder.decode(au, base + (idx * 166_667) as i64) {
                Ok(frames) => {
                    total += frames.len();
                }
                Err(_) => {}
            }
            idx += 1;
        }
        println!("replaybig toplam: {total} output / {idx} frame");
        return;
    }
    if codec_arg == "replay" {
        // production wirestream birebir replay — framing: len(4)+key(1)+wire(1)+payload
        let decoder = match riflo_host_win::MftDecoder::with_codec_sized(
            riflo_host_win::DecodeCodec::H264,
            640,
            480,
        ) {
            Ok(d) => {
                println!("lib decoder kuruldu");
                d
            }
            Err(e) => {
                println!("lib decoder HATA: {e}");
                return;
            }
        };
        let mut pos = 0usize;
        let mut idx = 0usize;
        let mut total = 0usize;
        while pos + 6 <= data.len() {
            let len = u32::from_be_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]])
                as usize;
            let key = data[pos + 4];
            pos += 6;
            if pos + len > data.len() {
                break;
            }
            let au = &data[pos..pos + len];
            pos += len;
            match decoder.decode(au, (idx * 166_667) as i64) {
                Ok(frames) => {
                    if !frames.is_empty() {
                        println!(
                            "f{idx} key={key}: OUTPUT {}x{}",
                            frames[0].width, frames[0].height
                        );
                        total += frames.len();
                    }
                }
                Err(e) => println!("f{idx}: hata {e}"),
            }
            idx += 1;
        }
        println!("toplam: {total} output / {idx} frame");
        return;
    }
    if codec_arg == "h264lib" {
        // production ile birebir yol: lib MftDecoder + AU-AU length-prefixed
        // stream formati: her AU 4-byte outer length + payload (payload: nal'ler lp)
        let decoder = match riflo_host_win::MftDecoder::with_codec_sized(
            riflo_host_win::DecodeCodec::H264,
            640,
            480,
        ) {
            Ok(d) => {
                println!("lib decoder kuruldu");
                d
            }
            Err(e) => {
                println!("lib decoder HATA: {e}");
                return;
            }
        };
        let mut pos = 0usize;
        let mut au_index = 0usize;
        let mut total_out = 0usize;
        while pos + 4 <= data.len() {
            let len = u32::from_be_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]])
                as usize;
            pos += 4;
            if pos + len > data.len() {
                break;
            }
            let au = &data[pos..pos + len];
            pos += len;
            match decoder.decode(au, (au_index * 166_667) as i64) {
                Ok(frames) => {
                    if !frames.is_empty() {
                        for f in &frames {
                            println!(
                                "AU{au_index}: OUTPUT {}x{} len={}",
                                f.width,
                                f.height,
                                f.nv12.len()
                            );
                        }
                        total_out += frames.len();
                    }
                }
                Err(e) => println!("AU{au_index}: hata {e}"),
            }
            au_index += 1;
        }
        println!("toplam: {total_out} frame / {au_index} AU");
        // karsilastirma: tum AU'larin payload'larini tek blob'ta birlestirip tek decode
        let decoder2 = riflo_host_win::MftDecoder::with_codec_sized(
            riflo_host_win::DecodeCodec::H264,
            640,
            480,
        )
        .expect("decoder2");
        let mut blob = Vec::new();
        let mut p = 0usize;
        while p + 4 <= data.len() {
            let len = u32::from_be_bytes([data[p], data[p + 1], data[p + 2], data[p + 3]]) as usize;
            p += 4;
            if p + len > data.len() {
                break;
            }
            blob.extend_from_slice(&data[p..p + len]);
            p += len;
        }
        match decoder2.decode(&blob, 0) {
            Ok(frames) => println!("BLOB: {} frame cikti", frames.len()),
            Err(e) => println!("BLOB hata: {e}"),
        }
        return;
    }
    if codec_arg != "h264" {
        // decoder'in gercekten kabul ettigi input type'lari listele
        {
            use windows::Win32::Media::MediaFoundation::*;
            unsafe {
                let _ = MFStartup(MF_VERSION, MFSTARTUP_FULL);
                let input = MFT_REGISTER_TYPE_INFO {
                    guidMajorType: MFMediaType_Video,
                    guidSubtype: MFVideoFormat_HEVC,
                };
                let output = MFT_REGISTER_TYPE_INFO {
                    guidMajorType: MFMediaType_Video,
                    guidSubtype: MFVideoFormat_NV12,
                };
                let flags = MFT_ENUM_FLAG(
                    MFT_ENUM_FLAG_HARDWARE.0
                        | MFT_ENUM_FLAG_SYNCMFT.0
                        | MFT_ENUM_FLAG_LOCALMFT.0
                        | MFT_ENUM_FLAG_SORTANDFILTER.0,
                );
                let mut activates: *mut Option<IMFActivate> = std::ptr::null_mut();
                let mut count = 0u32;
                if MFTEnumEx(
                    MFT_CATEGORY_VIDEO_DECODER,
                    flags,
                    Some(&input),
                    Some(&output),
                    &mut activates,
                    &mut count,
                )
                .is_ok()
                    && count > 0
                {
                    let list = std::slice::from_raw_parts(activates, count as usize);
                    for act in list.iter().flatten().take(1) {
                        if let Ok(transform) = act.ActivateObject::<IMFTransform>() {
                            for i in 0..16u32 {
                                match transform.GetInputAvailableType(0, i) {
                                    Ok(t) => {
                                        let sub = t
                                            .GetGUID(&MF_MT_SUBTYPE)
                                            .map(|g| format!("{g:?}"))
                                            .unwrap_or_else(|_| "?".into());
                                        let has_size = t.GetUINT64(&MF_MT_FRAME_SIZE).is_ok();
                                        println!(
                                            "input type {i}: subtype={} frame_size={}",
                                            &sub[..sub.len().min(48)],
                                            has_size
                                        );
                                    }
                                    Err(_) => break,
                                }
                            }
                            println!("HEVC guid: {:?}", MFVideoFormat_HEVC);
                            println!("HEVC_ES guid: {:?}", MFVideoFormat_HEVC_ES);
                            println!("NV12 guid: {:?}", MFVideoFormat_NV12);
                        }
                    }
                }
            }
        }
        // HEVC — lib decoder (enum aktivasyonu) + decode() dongusu ile gercek yol testi
        let decoder = match riflo_host_win::MftDecoder::with_codec_sized(
            riflo_host_win::DecodeCodec::Hevc,
            640,
            480,
        ) {
            Ok(d) => {
                println!("lib decoder kuruldu");
                d
            }
            Err(e) => {
                println!("lib decoder HATA: {e}");
                return;
            }
        };
        for round in 0..6 {
            match decoder.decode(&data, round * 16_666_667) {
                Ok(frames) => {
                    println!("round{round}: {} frame", frames.len());
                    for f in &frames {
                        println!("  {}x{} nv12_len={}", f.width, f.height, f.nv12.len());
                    }
                    if !frames.is_empty() {
                        println!("HEVC DECODE BASARILI");
                        return;
                    }
                }
                Err(e) => println!("round{round}: hata {e}"),
            }
        }
        println!("hevc: frame yok");
        return;
    }

    unsafe {
        let _ = windows::Win32::System::Com::CoInitializeEx(
            None,
            windows::Win32::System::Com::COINIT_MULTITHREADED,
        );
        let _ = MFStartup(MF_VERSION, 0);

        let (clsid, es_subtype) = if codec_arg == "h264" {
            (CLSID_MSH264DecoderMFT, MFVideoFormat_H264_ES)
        } else {
            (CLSID_MSH265DecoderMFT, MFVideoFormat_HEVC_ES)
        };
        let decoder: IMFTransform = match windows::Win32::System::Com::CoCreateInstance(
            &clsid,
            None,
            windows::Win32::System::Com::CLSCTX_ALL,
        ) {
            Ok(d) => {
                println!("CoCreateInstance OK");
                d
            }
            Err(e) => {
                println!("CoCreateInstance HATA {:#x}", e.code().0 as u32);
                return;
            }
        };

        // input: yalniz major+subtype(ES)
        let in_type = MFCreateMediaType().unwrap();
        in_type
            .SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
            .unwrap();
        in_type.SetGUID(&MF_MT_SUBTYPE, &es_subtype).unwrap();
        match decoder.SetInputType(0, &in_type, 0) {
            Ok(()) => println!("SetInputType OK"),
            Err(e) => println!("SetInputType HATA {:#x}", e.code().0 as u32),
        }
        // output: ilk available type — decoder'in kendi önerisi
        match decoder.GetOutputAvailableType(0, 0) {
            Ok(out_type) => match decoder.SetOutputType(0, &out_type, 0) {
                Ok(()) => println!("SetOutputType OK"),
                Err(e) => println!("SetOutputType HATA {:#x}", e.code().0 as u32),
            },
            Err(e) => println!("GetOutputAvailableType HATA {:#x}", e.code().0 as u32),
        }

        // tek sample, tum dosya
        let buffer = MFCreateMemoryBuffer(data.len() as u32).unwrap();
        let mut lock: *mut u8 = std::ptr::null_mut();
        let mut maxlen = 0u32;
        let mut curlen = 0u32;
        buffer
            .Lock(&mut lock, Some(&mut maxlen), Some(&mut curlen))
            .unwrap();
        std::ptr::copy_nonoverlapping(data.as_ptr(), lock, data.len());
        let _ = buffer.Unlock();
        buffer.SetCurrentLength(data.len() as u32).unwrap();
        let sample = MFCreateSample().unwrap();
        sample.AddBuffer(&buffer).unwrap();
        let _ = sample.SetSampleTime(0);
        let _ = sample.SetSampleDuration(1);

        match decoder.ProcessInput(0, &sample, 0) {
            Ok(()) => println!("ProcessInput OK"),
            Err(e) => println!("ProcessInput HATA {:#x}", e.code().0 as u32),
        }
        let _ = decoder.ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0);

        let mut output_count = 0;
        let mut sample_size = 0u32;
        let mut rounds = 0;
        loop {
            rounds += 1;
            if rounds > 24 {
                println!("round limiti");
                break;
            }
            let out_sample = MFCreateSample().unwrap();
            if sample_size > 0 {
                let out_buf = MFCreateMemoryBuffer(sample_size).unwrap();
                out_sample.AddBuffer(&out_buf).unwrap();
            }
            let mut obuf = [MFT_OUTPUT_DATA_BUFFER {
                dwStreamID: 0,
                pSample: std::mem::ManuallyDrop::new(Some(out_sample)),
                dwStatus: 0,
                pEvents: std::mem::ManuallyDrop::new(None),
            }];
            let mut status = 0u32;
            let r = decoder.ProcessOutput(0, &mut obuf, &mut status);
            let returned =
                std::mem::replace(&mut obuf[0].pSample, std::mem::ManuallyDrop::new(None));
            let s = std::mem::ManuallyDrop::into_inner(returned);
            if r.is_err() {
                let code = r.unwrap_err().code().0 as u32;
                if code == 0xc00d6d61 {
                    // stream change — ornekteki kalip: available type + sample size oku
                    if let Ok(t) = decoder.GetOutputAvailableType(0, 0) {
                        if let Ok(sz) = t.GetUINT32(&MF_MT_SAMPLE_SIZE) {
                            sample_size = sz;
                            println!("round{rounds}: stream change — sample_size={sz}");
                        }
                        let _ = decoder.SetOutputType(0, &t, 0);
                    }
                    continue;
                }
                println!("round{rounds}: ProcessOutput {:#x}", code);
                break;
            }
            let len = s
                .as_ref()
                .and_then(|x| x.GetTotalLength().ok())
                .unwrap_or(0);
            println!("round{rounds}: OUTPUT len={len}");
            if len > 0 {
                output_count += 1;
            }
        }
        println!("toplam output: {output_count}");
    }
}

#[cfg(not(windows))]
fn main() {
    eprintln!("mfttest yalnizca Windows hedefinde calisir");
}
