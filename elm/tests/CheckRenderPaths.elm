port module CheckRenderPaths exposing (main)

import Bytes.Encode as Bytes
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9 as PhraseV9


port results : Encode.Value -> Cmd msg


type alias Flags =
    { model : List Int, vectors : List { value : String, phrase : String } }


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
                        (\vector -> PhraseV9.encode model vector.value /= Ok vector.phrase || PhraseV9.decode model vector.phrase /= Ok vector.value)
                        flags.vectors
            in
            Encode.object
                [ ( "checked", Encode.int (List.length flags.vectors) )
                , ( "failures", Encode.int (List.length failures) )
                , ( "firstFailure", Encode.string (Maybe.withDefault "" (List.head failures |> Maybe.map .value)) )
                ]
