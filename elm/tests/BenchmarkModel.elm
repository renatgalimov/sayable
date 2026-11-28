port module BenchmarkModel exposing (main)

import Bytes.Encode as Bytes
import Platform
import Sayable.PhraseV9 as PhraseV9


port results : Bool -> Cmd msg


main : Program (List Int) () Never
main =
    Platform.worker
        { init = \bytes ->
            ( ()
            , results
                (case PhraseV9.loadModel (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 bytes))) of
                    Ok _ ->
                        True

                    Err _ ->
                        False
                )
            )
        , update = \message _ -> never message
        , subscriptions = \_ -> Sub.none
        }
