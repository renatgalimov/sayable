module Sayable.PhraseV9.Model exposing (Beginning, DecodingTables, Last, Middle, ModelError, Tables, beginning, beginningEnding, beginningText, decoding, firstMiddle, lastEnding, lastText, load, middleEnding, middleText, secondMiddle)

import Array exposing (Array)
import Bitwise
import Bytes exposing (Bytes)
import Bytes.Decode as Decode exposing (Decoder)
import Dict exposing (Dict)
import Result exposing (andThen, fromMaybe)
import Set


type alias ModelError =
    String


type Tables
    = Tables { decode : DecodingTables, render : Graph }


type alias DecodingTables =
    { tokens : Array (Maybe String)
    , beginnings : Array Int
    , middleRows : Array (Array Int)
    , endingRows : Array (Array Int)
    , contextRows : Dict Int Int
    }


type alias ModelHeader =
    { magic : String
    , pairBits : Array Int
    , tripleCount : Int
    }


type alias ModelPrefix =
    { pairBits : Array Int
    , tripleCodeBytes : Array Int
    , referenceBytes : Array Int
    , referenceHighBits : Array Int
    , beginningDeltas : Array Int
    , middleLowBytes : Array Int
    }


type alias ModelSections =
    { prefix : ModelPrefix
    , middleHighBits : Array Int
    , endingBytes : Array Int
    }


{-| Decode and validate model bytes, returning an error for malformed or invalid input. -}
load : Bytes -> Result ModelError Tables
load bytes =
    Decode.decode (modelDecoder (Bytes.width bytes)) bytes
        |> Maybe.withDefault (Err "Unable to decode model bytes")


{-| Decode the requested number of unsigned bytes into an array. -}
readArray : Int -> Decoder (Array Int)
readArray count =
    Decode.loop ( count, [] )
        (\( remaining, items ) ->
            if remaining == 0 then
                Decode.succeed (Decode.Done (Array.fromList (List.reverse items)))

            else
                Decode.map (\item -> Decode.Loop ( remaining - 1, item :: items )) Decode.unsignedInt8
        )


{-| Decode the model header and then validate and decode its body. -}
modelDecoder : Int -> Decoder (Result ModelError Tables)
modelDecoder width =
    Decode.map3 ModelHeader
        (Decode.string 10)
        (readArray 85)
        Decode.unsignedInt8
        |> Decode.andThen (decodeModelBody width)


{-| Reject an invalid header or length, or decode the model sections. -}
decodeModelBody : Int -> ModelHeader -> Decoder (Result ModelError Tables)
decodeModelBody width header =
    if header.magic /= "\u{0009}phrase-v9" then
        Decode.succeed (Err "Invalid model header")

    else if Bitwise.and 128 (get 84 header.pairBits) == 0 then
        Decode.succeed (Err "Invalid sparse model marker")

    else if width /= 81504 + 2 * header.tripleCount then
        Decode.succeed (Err ("Invalid model length: expected " ++ String.fromInt (81504 + 2 * header.tripleCount) ++ " bytes, received " ++ String.fromInt width))

    else
        Decode.map5
            (\tripleCodeBytes referenceBytes referenceHighBits beginningDeltas middleLowBytes ->
                { pairBits = header.pairBits
                , tripleCodeBytes = tripleCodeBytes
                , referenceBytes = referenceBytes
                , referenceHighBits = referenceHighBits
                , beginningDeltas = beginningDeltas
                , middleLowBytes = middleLowBytes
                }
            )
            (readArray (2 * header.tripleCount))
            (readArray 1024)
            (readArray 256)
            (readArray 256)
            (readArray 49152)
            |> Decode.andThen decodeModelRows


{-| Decode the remaining rows and build the validated model. -}
decodeModelRows : ModelPrefix -> Decoder (Result ModelError Tables)
decodeModelRows prefix =
    Decode.map2
        (\middleHighBits endingBytes -> build { prefix = prefix, middleHighBits = middleHighBits, endingBytes = endingBytes })
        (readArray 6144)
        (readArray 24576)


{-| Return an integer array element, defaulting to zero when the index is absent. -}
get : Int -> Array Int -> Int
get index values =
    Array.get index values |> Maybe.withDefault 0


{-| Convert a numeric code to a two-letter spelling, or a three-letter spelling for other sizes. -}
spelling : Int -> Int -> String
spelling size code =
    if size == 2 then
        String.fromList [ Char.fromCode (97 + code // 26), Char.fromCode (97 + modBy 26 code) ]

    else
        String.fromList [ Char.fromCode (97 + code // 676), Char.fromCode (97 + modBy 26 (code // 26)), Char.fromCode (97 + modBy 26 code) ]


{-| Validate token pools, references, and prefix-free rows, then build decoding and rendering tables. -}
build : ModelSections -> Result ModelError Tables
build { prefix, middleHighBits, endingBytes } =
    let
        { pairBits, tripleCodeBytes, referenceBytes, referenceHighBits, beginningDeltas, middleLowBytes } =
            prefix

        pairCodes =
            List.range 0 675 |> List.filter (\i -> Bitwise.and (get (i // 8) pairBits) (Bitwise.shiftLeftBy (modBy 8 i) 1) /= 0)

        tripleCodes =
            List.range 0 (Array.length tripleCodeBytes // 2 - 1)
                |> List.map (\i -> 256 * get (2 * i) tripleCodeBytes + get (2 * i + 1) tripleCodeBytes)

        pool =
            Array.fromList (List.map (spelling 2) pairCodes ++ List.map (spelling 3) tripleCodes)

        refAt i =
            get i referenceBytes + 256 * Bitwise.and 3 (Bitwise.shiftRightZfBy (2 * modBy 4 i) (get (i // 4) referenceHighBits))

        tokens =
            Array.initialize 1024 (\i -> Array.get (refAt i) pool)

        beginnings =
            Array.initialize 256 (\i -> modBy 256 (i + get i beginningDeltas))

        middleAt i =
            512 + get i middleLowBytes + 256 * Bitwise.and 1 (Bitwise.shiftRightZfBy (modBy 8 i) (get (i // 8) middleHighBits))

        middleRows =
            Array.initialize 768 (\row -> Array.initialize 64 (\i -> middleAt (row * 64 + i)))

        endingRows =
            Array.initialize 768 (\row -> Array.initialize 32 (\i -> 256 + get (row * 32 + i) endingBytes))

        validToken ( i, text ) =
            case text of
                Nothing ->
                    True

                Just value ->
                    String.length value == 2 || (i >= 256 && i < 512 && String.length value == 3)

        validRow row =
            prefixFree tokens (Array.toList (Array.get row middleRows |> Maybe.withDefault Array.empty) ++ Array.toList (Array.get row endingRows |> Maybe.withDefault Array.empty))

        firstInvalidReference =
            List.range 0 1023 |> List.filter (\i -> refAt i /= 1023 && refAt i >= Array.length pool) |> List.head

        firstInvalidToken =
            Array.toIndexedList tokens |> List.filter (not << validToken) |> List.head


        firstInvalidTriple =
            List.filter (\i -> i >= 17576) tripleCodes |> List.head
    in
    if Bitwise.and 112 (get 84 pairBits) /= 0 then
        Err "Invalid token pool: reserved pair bits are set"

    else if not (strictlyIncreasing tripleCodes) then
        Err "Invalid token pool: triple codes are not strictly increasing"

    else
        case ( firstInvalidTriple, firstInvalidReference, firstInvalidToken ) of
            ( Just code, _, _ ) ->
                Err ("Invalid token pool: triple code " ++ String.fromInt code ++ " is out of range")

            ( _, Just i, _ ) ->
                Err ("Invalid token reference at index " ++ String.fromInt i ++ ": " ++ String.fromInt (refAt i) ++ " (pool size " ++ String.fromInt (Array.length pool) ++ ")")

            ( _, _, Just ( i, _ ) ) ->
                Err ("Invalid token at index " ++ String.fromInt i ++ ": expected a two-letter token")

            _ ->
                if not (prefixFree tokens (Array.toList beginnings)) then
                    Err "Invalid beginnings: tokens are not prefix-free"

                else
                    case List.range 0 767 |> List.filter (not << validRow) |> List.head of
                        Just row ->
                            Err ("Invalid context row " ++ String.fromInt row ++ ": tokens are not prefix-free")

                        Nothing ->
                            let
                                contextRows =
                                    Array.toList beginnings ++ List.range 512 1023 |> List.indexedMap (\i token -> ( token, i )) |> Dict.fromList
                            in
                            compileRender
                                { tokens = tokens
                                , beginnings = beginnings
                                , middleRows = middleRows
                                , endingRows = endingRows
                                , contextRows = contextRows
                                }
                                |> andThen
                                    (\render ->
                                        let
                                            referenced =
                                                List.range 0 1023 |> List.map refAt |> List.filter ((/=) 1023) |> Set.fromList

                                            orphan =
                                                List.range 0 (Array.length pool - 1) |> List.filter (\i -> not (Set.member i referenced)) |> List.head
                                        in
                                        case orphan of
                                            Just i ->
                                                Err ("Invalid token pool: unreferenced spelling " ++ (Array.get i pool |> Maybe.withDefault ""))

                                            Nothing ->
                                                Ok
                                                    (Tables
                                                        { decode =
                                                            { tokens = tokens
                                                            , beginnings = beginnings
                                                            , middleRows = middleRows
                                                            , endingRows = endingRows
                                                            , contextRows = contextRows
                                                            }
                                                        , render = render
                                                        }
                                                    )
                                    )


{-| Check that each integer is greater than the previous one. -}
strictlyIncreasing : List Int -> Bool
strictlyIncreasing values =
    case values of
        a :: b :: rest ->
            a < b && strictlyIncreasing (b :: rest)

        _ ->
            True


{-| Check that the referenced, present token strings are pairwise prefix-free. -}
prefixFree : Array (Maybe String) -> List Int -> Bool
prefixFree tokens ids =
    let
        check words =
            case words of
                a :: b :: rest ->
                    not (String.startsWith a b) && check (b :: rest)

                _ ->
                    True
    in
    ids |> List.filterMap (\i -> Array.get i tokens |> Maybe.withDefault Nothing) |> List.sort |> check


type Beginning
    = Beginning First


type Middle
    = Middle Next


type Last
    = Last Leaf

type Graph
    = Graph (Array First)


type alias Leaf =
    { text : String, endings : Array String }


type alias Next =
    { leaf : Leaf, middles : Array Leaf }


type alias First =
    { leaf : Leaf, middles : Array Next }


type alias Source =
    { tokens : Array (Maybe String)
    , beginnings : Array Int
    , middleRows : Array (Array Int)
    , endingRows : Array (Array Int)
    , contextRows : Dict Int Int
    }


{-| Build the finite rendering graph, returning an error for missing or invalid entries and rows. -}
compileRender : Source -> Result String Graph
compileRender source =
    let
        tokenText id =
            Array.get id source.tokens |> Maybe.withDefault Nothing |> fromMaybe ("missing token " ++ String.fromInt id)

        middleChoices count token =
            Dict.get token source.contextRows
                |> fromMaybe ("missing context for token " ++ String.fromInt token)
                |> andThen (\context -> renderRow 64 context source.middleRows)
                |> Result.map (List.take count)

        leaf token =
            Result.map2 Tuple.pair
                (tokenText token)
                (Dict.get token source.contextRows |> fromMaybe ("missing context for token " ++ String.fromInt token))
                |> andThen
                    (\( text, context ) ->
                        renderRow 32 context source.endingRows
                            |> andThen (traverse tokenText)
                            |> Result.map (\endings -> { text = text, endings = Array.fromList endings })
                    )

        choices count token available =
            middleChoices count token
                |> andThen (traverse (\id -> Dict.get id available |> fromMaybe ("invalid middle token " ++ String.fromInt id)))
                |> Result.map Array.fromList

        next leaves token =
            Dict.get token leaves
                |> fromMaybe ("invalid middle token " ++ String.fromInt token)
                |> andThen (\tokenLeaf -> choices 32 token leaves |> Result.map (\middles -> { leaf = tokenLeaf, middles = middles }))

        first nexts token =
            leaf token
                |> andThen (\tokenLeaf -> choices 64 token nexts |> Result.map (\middles -> { leaf = tokenLeaf, middles = middles }))

        collect count ids =
            traverse (middleChoices count) ids |> Result.map (Set.fromList << List.concat)
    in
    if Array.length source.beginnings /= 256 then
        Err "Invalid beginning row length"

    else
        collect 64 (Array.toList source.beginnings)
            |> andThen
                (\firstIds ->
                    collect 32 (Set.toList firstIds)
                        |> Result.map (\secondIds -> { firstMiddleIds = firstIds, reachableMiddleIds = Set.union firstIds secondIds })
                )
            |> andThen
                (\middleIds ->
                    let
                        contexts =
                            Array.toList source.beginnings ++ Set.toList middleIds.reachableMiddleIds
                    in
                    traverse
                        (\id ->
                            Dict.get id source.contextRows
                                |> fromMaybe ("missing context for token " ++ String.fromInt id)
                                |> andThen (\context -> renderRow 32 context source.endingRows)
                        )
                        contexts
                        |> Result.map (\endings -> { middleIds = middleIds, reachable = Set.fromList (contexts ++ List.concat endings) })
                )
            |> andThen
                (\graphIds ->
                    let
                        unusedPresent =
                            List.range 0 1023
                                |> List.filter (\id -> not (Set.member id graphIds.reachable) && (Array.get id source.tokens |> Maybe.withDefault Nothing) /= Nothing)
                    in
                    case List.head unusedPresent of
                        Just id ->
                            Err ("Invalid model: unused " ++ (if id < 256 then "beginning" else if id < 512 then "ending" else "middle") ++ " token " ++ String.fromInt id ++ " is present")

                        Nothing ->
                            Ok graphIds.middleIds
                )
            |> andThen
                (\middleIds ->
                    traverse (\id -> leaf id |> Result.map (Tuple.pair id)) (Set.toList middleIds.reachableMiddleIds)
                        |> Result.map (\leaves -> { firstMiddleIds = middleIds.firstMiddleIds, leaves = Dict.fromList leaves })
                )
            |> andThen
                (\compiled ->
                    traverse (\id -> next compiled.leaves id |> Result.map (Tuple.pair id)) (Set.toList compiled.firstMiddleIds)
                        |> Result.map Dict.fromList
                )
            |> andThen (\nexts -> traverse (first nexts) (Array.toList source.beginnings))
            |> Result.map (Graph << Array.fromList)


{-| Return a context row as a list, or an error if it is missing or has the wrong length. -}
renderRow : Int -> Int -> Array (Array a) -> Result String (List a)
renderRow expected index rows =
    Array.get index rows
        |> fromMaybe ("missing context row " ++ String.fromInt index)
        |> andThen
            (\values ->
                if Array.length values == expected then
                    Ok (Array.toList values)

                else
                    Err ("invalid context row length " ++ String.fromInt index)
            )


{-| Apply a result-producing function to each item, returning an error if any application fails. -}
traverse : (a -> Result x b) -> List a -> Result x (List b)
traverse f =
    List.foldr (\item acc -> Result.map2 (::) (f item) acc) (Ok [])



{-| Expose the decoding tables from a validated model. -}
decoding : Tables -> DecodingTables
decoding (Tables tables) =
    tables.decode


{-| Select a beginning by index, or return Nothing if the index is out of range. -}
beginning : Int -> Tables -> Maybe Beginning
beginning index (Tables tables) =
    case tables.render of
        Graph values ->
            Array.get index values |> Maybe.map Beginning


{-| Return the text of a beginning token. -}
beginningText : Beginning -> String
beginningText (Beginning first) =
    first.leaf.text


{-| Return the text of a first middle token. -}
middleText : Middle -> String
middleText (Middle next) =
    next.leaf.text


{-| Return the text of a second middle token. -}
lastText : Last -> String
lastText (Last leaf) =
    leaf.text


{-| Select an ending after a beginning, or return Nothing if the index is out of range. -}
beginningEnding : Int -> Beginning -> Maybe String
beginningEnding index (Beginning first) =
    Array.get index first.leaf.endings


{-| Select an ending after a first middle, or return Nothing if the index is out of range. -}
middleEnding : Int -> Middle -> Maybe String
middleEnding index (Middle next) =
    Array.get index next.leaf.endings


{-| Select an ending after a second middle, or return Nothing if the index is out of range. -}
lastEnding : Int -> Last -> Maybe String
lastEnding index (Last leaf) =
    Array.get index leaf.endings


{-| Select a first middle after a beginning, or return Nothing if the index is out of range. -}
firstMiddle : Int -> Beginning -> Maybe Middle
firstMiddle index (Beginning first) =
    Array.get index first.middles |> Maybe.map Middle


{-| Select a second middle after a first middle, or return Nothing if the index is out of range. -}
secondMiddle : Int -> Middle -> Maybe Last
secondMiddle index (Middle next) =
    Array.get index next.middles |> Maybe.map Last
