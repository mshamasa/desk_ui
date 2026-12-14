# message.zig

Whole messages: encode for sending, decode after reading. `Encoder.zig` and `Decoder.zig` do the
values; this file does the header around them.

## encode(gpa, header, body)

```
encode(gpa, header, body)                         → bytes (caller frees)
├─ isValidHeader(header)                          → bool; required fields, names, signature
├─ encodeHeader(gpa, out, header, body length)
│  ├─ Encoder.init(out, "yyyyuua(yv)")            → Encoder
│  ├─ byte × 4, uint32 × 2                        endian, type, flags, version, body length, serial
│  ├─ beginArray                                  → Array
│  │  └─ putField × each field that is set        (y code, v value)
│  └─ Array.end, Encoder.finish
├─ pad to 8
└─ append body
```

## decode(bytes)

```
decode(bytes)                                     → Message (slices into bytes)
├─ totalLength(first 16 bytes)                    → length; must equal bytes.len
├─ decodeHeader(bytes up to the fields' end)      → Header
│  ├─ Decoder.init(bytes, "yyyyuua(yv)")          → Decoder
│  ├─ byte × 4, uint32 × 2
│  └─ array → for each entry: byte, variant
│     └─ readField(header, code, variant)         unknown codes: skipped
├─ isValidHeader(header)                          → bool
├─ check the padding before the body              zeros
└─ checkBody(body, signature)                     Decoder.skipRest: the whole body must match
```

## A reader frames messages with totalLength

```
peek 16 bytes
├─ totalLength(first 16 bytes)                    → length
├─ read length bytes                              → bytes
└─ decode(bytes)                                  → Message
```

## Reading a body (Decoder)

```
Message.bodyDecoder()                             → Decoder over the body
├─ string, uint32, …                              → value; checks the signature
├─ array()                                        → Array
│  └─ Array.next()                                → ?*Decoder for one element
│     (a struct or dict entry is open; fields not read are skipped)
├─ variant()                                      → Decoder with the variant's own signature
└─ skip(), skipRest()
```
