sem Box = "A shipping box";
sem Box.label = "Printed address label";
sem pack.b = "The box to pack";

impl Box {
    sem weight = "Weight in kilograms";
}

impl ship(b: Box) -> str {
    sem Box.label = "Customs declaration label";
    return pack(b);
}
