module Sayable.PhraseV9.Bits exposing (BitField, Buffer, ReadBits, empty, fromWords, isFull, offset, read, toWords, write)

import Array exposing (Array)
import Bitwise
import Result exposing (andThen)


type Buffer
    = Buffer { octets : Array Int, offset : Int }


type ValidatedBitRange
    = ValidatedBitRange { width : Int, buffer : Buffer }


type alias ReadBits =
    { value : Int
    , remainingBits : Buffer
    }


type alias BitField =
    { width : Int
    , value : Int
    }


{-| An all-zero 64-bit buffer with its offset at zero. -}
empty : Buffer
empty =
    Buffer { octets = Array.repeat 8 0, offset = 0 }


{-| Splits validated 32-bit words into little-endian octets at offset zero. -}
fromWords : { high : Int, low : Int } -> Buffer
fromWords { high, low } =
    let
        octets word =
            List.map (\shift -> Bitwise.and 0xFF (Bitwise.shiftRightZfBy shift word)) [ 0, 8, 16, 24 ]
    in
    Buffer { octets = Array.fromList (octets low ++ octets high), offset = 0 }


{-| Return whether the offset has reached the 64-bit capacity. -}
isFull : Buffer -> Bool
isFull buffer =
    offset buffer == 64


{-| Return the number of bits the cursor has passed. -}
offset : Buffer -> Int
offset (Buffer buffer) =
    buffer.offset


{-| Return a checked bit range only if its width is supported and fits the remaining space. -}
validateBitRange : Int -> Buffer -> Result String ValidatedBitRange
validateBitRange width buffer =
    let
        details =
            "at offset " ++ String.fromInt (offset buffer) ++ " with width " ++ String.fromInt width ++ " and capacity 64: "
    in
    -- Wider fields cannot guarantee exact Elm Int values on JavaScript.
    if width < 0 || width > 53 then
        Err (details ++ "invalid width (expected 0..53)")

    else if width > 64 - offset buffer then
        Err (details ++ "exceeds capacity")

    else
        Ok (ValidatedBitRange { width = width, buffer = buffer })


{-| Read up to 53 bits least-significant bit first and advance the offset by width, or return an error. -}
read : Int -> Buffer -> Result String ReadBits
read requestedWidth buffer =
    validateBitRange requestedWidth buffer
        |> Result.mapError (\reason -> "read " ++ reason)
        |> Result.map
            (\(ValidatedBitRange range) ->
                let
                    (Buffer bufferState) =
                        range.buffer

                    bit index =
                        let
                            position = bufferState.offset + index
                            byte = Array.get (position // 8) bufferState.octets |> Maybe.withDefault 0
                        in
                        modBy 2 (byte // (2 ^ modBy 8 position)) * (2 ^ index)
                in
                { value = List.range 0 (range.width - 1) |> List.map bit |> List.sum
                , remainingBits = Buffer { bufferState | offset = bufferState.offset + range.width }
                }
            )


{-| Write up to 53 bits least-significant bit first and advance the offset by width, or reject invalid input. -}
write : BitField -> Buffer -> Result String Buffer
write field buffer =
    validateBitRange field.width buffer
        |> Result.mapError (\reason -> "write " ++ reason)
        |> andThen
            (\(ValidatedBitRange range) ->
                let
                    (Buffer bufferState) =
                        range.buffer
                in
                if field.value < 0 || field.value >= 2 ^ range.width then
                    Err ("write at offset " ++ String.fromInt bufferState.offset ++ " with width " ++ String.fromInt range.width ++ " and capacity 64: invalid value " ++ String.fromInt field.value)

                else
                    let
                        put index octets =
                            let
                                position = bufferState.offset + index
                                byteIndex = position // 8
                                byte = Array.get byteIndex octets |> Maybe.withDefault 0
                                place = 2 ^ modBy 8 position
                                old = modBy 2 (byte // place)
                                bit = modBy 2 (field.value // (2 ^ index))
                            in
                            Array.set byteIndex (byte + (bit - old) * place) octets
                    in
                    Ok
                        (Buffer
                            { octets = List.foldl put bufferState.octets (List.range 0 (range.width - 1))
                            , offset = bufferState.offset + range.width
                            }
                        )
            )


{-| Assembles the buffer octets into unsigned words, ignoring the offset. -}
toWords : Buffer -> { high : Int, low : Int }
toWords (Buffer buffer) =
    let
        wordAt start =
            buffer.octets
                |> Array.slice start (start + 4)
                |> Array.foldr (\octet word -> word * 256 + octet) 0
    in
    { high = wordAt 4, low = wordAt 0 }
