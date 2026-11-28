port module CheckVectors exposing (main)

import Bytes.Encode as Bytes
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9 as PhraseV9


port vectorResults : Encode.Value -> Cmd msg


type alias Flags =
    { model : List Int
    , vectors : List Vector
    , invalid : List { caseName : String, phrase : String }
    , crossVectors : List Vector
    }


type alias Vector =
    { words : { high : Int, low : Int }, phrase : String }


main : Program Flags () Never
main =
    Platform.worker
        { init = \flags -> ( (), vectorResults (checkVectors flags) )
        , update = \message _ -> never message
        , subscriptions = \_ -> Sub.none
        }


checkVectors : Flags -> Encode.Value
checkVectors flags =
    case PhraseV9.loadModel (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 flags.model))) of
        Err _ ->
            Encode.string "phrase-v9 model rejected"

        Ok model ->
            Encode.object
                [ ( "numericMaximum"
                  , PhraseV9.fromWords { high = 0xFFFFFFFF, low = 0xFFFFFFFF }
                        |> Result.toMaybe
                        |> Maybe.andThen (PhraseV9.encode model >> Result.toMaybe)
                        |> Maybe.andThen (PhraseV9.decode model >> Result.toMaybe)
                        |> Maybe.map (PhraseV9.toWords >> encodeWords)
                        |> Maybe.withDefault Encode.null
                  )
                , ( "invalidWords"
                  , Encode.list (\words -> PhraseV9.fromWords words |> Result.map (always "unexpected success") |> encodeWordError)
                        [ { high = -1, low = 0 }
                        , { high = 0x000100000000, low = 0 }
                        , { high = 0, low = -1 }
                        , { high = 0, low = 0x000100000000 }
                        ]
                  )
                , ( "vectors", Encode.list (checkVector model) flags.vectors )
                , ( "reasons", Encode.list (decodeReason model) [ String.repeat 28 "a", String.join " " (List.repeat 10 "a"), "??? maan maan", "maan ??? maan", "maan maan", "maan maan maan", "maan maan maan matazion", "maan matakwara matarege", "maan matarege maitepai", "maan matarege matakwara" ] )
                , ( "crossValues", Encode.list (checkVector model) flags.crossVectors )
                , ( "rejected"
                  , flags.invalid
                        |> List.filter (\fixture -> Result.toMaybe (PhraseV9.decode model fixture.phrase) == Nothing)
                        |> Encode.list (\fixture -> Encode.string fixture.caseName)
                  )
                ]


decodeReason : PhraseV9.Model -> String -> Encode.Value
decodeReason model phrase =
    case PhraseV9.decode model phrase of
        Err (PhraseV9.InvalidPhrase reason) ->
            Encode.string reason

        Ok _ ->
            Encode.string "unexpected success"


{-| Serializes a UInt64 as numeric words for comparison with the reference fixtures. -}
encodeWords : { high : Int, low : Int } -> Encode.Value
encodeWords { high, low } =
    Encode.object [ ( "high", Encode.int high ), ( "low", Encode.int low ) ]


{-| Returns a constructor error, or marks an unexpected success. -}
encodeWordError : Result String String -> Encode.Value
encodeWordError value =
    case value of
        Err reason ->
            Encode.string reason

        Ok message ->
            Encode.string message


checkVector : PhraseV9.Model -> Vector -> Encode.Value
checkVector model fixture =
    Encode.object
        [ ( "words", PhraseV9.decode model fixture.phrase |> Result.map (PhraseV9.toWords >> encodeWords) |> Result.withDefault Encode.null )
        , ( "phrase"
          , PhraseV9.fromWords fixture.words
                |> Result.toMaybe
                |> Maybe.andThen (PhraseV9.encode model >> Result.toMaybe)
                |> Maybe.map Encode.string
                |> Maybe.withDefault Encode.null
          )
        ]
