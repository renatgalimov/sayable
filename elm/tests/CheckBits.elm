port module CheckBits exposing (main)

import Json.Encode as Encode
import Platform
import Result exposing (andThen)
import Sayable.PhraseV9.Bits as Bits


port results : Encode.Value -> Cmd msg


buffer : Bits.Buffer -> Encode.Value
buffer bits =
    Encode.object
        [ ( "high", Encode.int (Bits.toWords bits).high )
        , ( "low", Encode.int (Bits.toWords bits).low )
        , ( "offset", Encode.int (Bits.offset bits) )
        ]


result : (a -> Encode.Value) -> Result String a -> Encode.Value
result encode value =
    case value of
        Err message ->
            Encode.object [ ( "error", Encode.string message ) ]

        Ok actual ->
            encode actual


writeResult : Result String Bits.Buffer -> Encode.Value
writeResult =
    result (\actual -> Encode.object [ ( "buffer", buffer actual ) ])


readResult : Result String Bits.ReadBits -> Encode.Value
readResult =
    result
        (\{ value, remainingBits } ->
            Encode.object [ ( "value", Encode.int value ), ( "buffer", buffer remainingBits ) ]
        )


writeAndRead : Int -> Int -> Bits.Buffer -> Encode.Value
writeAndRead width value initial =
    let
        written =
            Bits.write { width = width, value = value } initial
    in
    Encode.object
        [ ( "write", writeResult written )
        , ( "read", written |> andThen (\actual -> Bits.read (Bits.offset initial) (Bits.fromWords (Bits.toWords actual)) |> andThen (.remainingBits >> Bits.read width)) |> readResult )
        ]


main : Program () () Never
main =
    Platform.worker
        { init = \_ ->
            let
                empty = Bits.empty
                nearEnd = Bits.read 53 empty |> andThen (.remainingBits >> Bits.read 10) |> Result.map .remainingBits
                overwritten = Bits.fromWords { high = 0, low = 255 }
                full = Bits.read 1 overwritten |> andThen (.remainingBits >> Bits.read 53) |> andThen (.remainingBits >> Bits.read 10) |> Result.map .remainingBits
            in
            ( ()
            , results <|
                Encode.list identity
                    [ readResult (Bits.read -1 empty)
                    , writeResult (Bits.write { width = -1, value = 0 } empty)
                    , readResult (nearEnd |> andThen (Bits.read 2))
                    , writeResult (nearEnd |> andThen (Bits.write { width = 2, value = 3 }))
                    , writeResult (Bits.write { width = 2, value = -1 } empty)
                    , writeResult (Bits.write { width = 2, value = 4 } empty)
                    , writeResult (Bits.write { width = 1, value = 0 } overwritten)
                    , Bits.read 7 empty |> result (.remainingBits >> writeAndRead 2 3)
                    , readResult (full |> andThen (Bits.read 0))
                    , readResult (Bits.read 54 empty)
                    , writeAndRead 53 9007199254740991 empty
                    , writeAndRead 53 4503599627370496 empty
                    , writeAndRead 53 7357130391268301 empty
                    , writeResult (full |> andThen (Bits.write { width = 0, value = 0 }))
                    , writeResult (full |> andThen (Bits.write { width = 0, value = 1 }))
                    ]
            )
        , update = \msg model -> never msg
        , subscriptions = \_ -> Sub.none
        }
