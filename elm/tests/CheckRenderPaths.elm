port module CheckRenderPaths exposing (main)

import Bytes.Encode as Bytes
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9 as PhraseV9


port results : Encode.Value -> Cmd msg


type alias Flags =
    { model : List Int, vectors : List { words : { high : Int, low : Int }, phrase : String } }


main : Program Flags () Never
main =
    Platform.worker
        { init = \flags -> ( (), results (check flags) )
        , update = \message _ -> never message
        , subscriptions = \_ -> Sub.none
        }


check : Flags -> Encode.Value
check flags =
    case PhraseV9.loadModel (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 flags.model))) of
        Err reason ->
            Encode.string reason

        Ok model ->
            let
                failures =
                    List.filter
                        (\vector ->
                            case PhraseV9.fromWords vector.words of
                                Ok value ->
                                    PhraseV9.encode model value /= Ok vector.phrase || PhraseV9.decode model vector.phrase /= Ok value

                                Err _ ->
                                    True
                        )
                        flags.vectors
            in
            Encode.object
                [ ( "checked", Encode.int (List.length flags.vectors) )
                , ( "failures", Encode.int (List.length failures) )
                , ( "firstFailure", Encode.string (Maybe.withDefault "" (List.head failures |> Maybe.map .phrase)) )
                ]
