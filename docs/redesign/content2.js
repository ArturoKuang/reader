// Round two adds a longer EPUB sample (Malthus, public domain) and a Markdown page written for this test.
// Round one keeps using content.js alone.
BOOKS.malthus.paras[4].s.push(
  { t: "Necessity, that imperious all pervading law of nature, restrains them within the prescribed bounds.", p: [["that imperious all pervading law of nature", "Need rules everything alive,"], ["restrains them within the prescribed bounds", "and it keeps life within limits."]] },
  { t: "The race of plants and the race of animals shrink under this great restrictive law.", p: [["shrink under this great restrictive law", "Plants and animals are all held back by it."]] },
  { t: "And the race of man cannot, by any efforts of reason, escape from it.", p: [["cannot, by any efforts of reason, escape", "People can’t think their way out of it either."]] },
  { t: "Among plants and animals its effects are waste of seed, sickness, and premature death.", p: [["waste of seed, sickness, and premature death", "In nature, the limit shows up as lost seeds, illness and early death."]] },
  { t: "Among mankind, misery and vice.", p: [["misery and vice", "In people, it shows up as suffering and bad behavior."]] },
);
BOOKS.malthus.paras[4].a.push(["The same limit holds plants, animals and people.", 5], ["In nature it means early death. In people it means misery and vice.", 6]);
BOOKS.malthus.paras.push({ s: [
  { t: "This natural inequality of the two powers of population and of production in the earth, and that great law of our nature which must constantly keep their effects equal, form the great difficulty that to me appears insurmountable in the way to the perfectibility of society.", p: [["This natural inequality of the two powers", "People multiply faster than food,"], ["must constantly keep their effects equal", "yet the two have to balance."], ["insurmountable in the way to the perfectibility of society", "He thinks that makes a perfect society impossible."]] },
  { t: "All other arguments are of slight and subordinate consideration in comparison of this.", p: [["slight and subordinate consideration", "Next to this, he says, every other argument is minor."]] },
  { t: "I see no way by which man can escape from the weight of this law which pervades all animated nature.", p: [["which pervades all animated nature", "Every living thing is under this law, and he sees no exception for people."]] },
  { t: "No fancied equality, no agrarian regulations in their utmost extent, could remove the pressure of it even for a single century.", p: [["No fancied equality, no agrarian regulations", "Sharing everything equally or reforming farmland"], ["even for a single century", "wouldn’t lift the pressure for even a hundred years."]] },
], a: [["People multiply faster than food, but the two must balance.", 0], ["He says this outweighs every other argument.", 1], ["No one can escape it, because it covers all living things.", 2], ["So sharing wealth or land can’t fix it for long.", 3]] });
Object.assign(GLOSS, {
  imperious: ["Giving orders that can’t be refused.", "He pictures need as a ruler."], prescribed: ["Set in advance.", "The limits that food and space allow."],
  premature: ["Too early.", "Dying before living a full life."], vice: ["Bad or immoral behavior.", "He means what people turn to when they’re desperate."],
  insurmountable: ["Impossible to get past.", "He sees no solution at all."], perfectibility: ["The ability to be made perfect.", "The hopeful idea he’s arguing against."],
  subordinate: ["Less important.", "Every other argument ranks below this one."], pervades: ["Spreads through every part of.", "Nothing alive is outside this law."],
  animated: ["Alive.", "“Animated nature” means all living things."], fancied: ["Imagined.", "He thinks real equality wouldn’t last."], agrarian: ["To do with farmland and who owns it.", "Laws that would share out the land."],
  geometrically: ["By multiplying at each step.", "1, 2, 4, 8. The jumps keep getting bigger."], arithmetically: ["By adding the same amount at each step.", "1, 3, 5, 7. The jumps stay the same."],
  factor: ["The number you multiply by.", "Here, 2 means doubling."], interval: ["The time between steps.", "How long one doubling takes."], geometric: ["Growing by multiplying.", "Both cases multiply, just at different speeds."],
  base: ["The starting amount.", "Where the doubling begins."], limit: ["A point that growth can’t pass.", "Here, food or space."], range: ["Python’s way to repeat something a set number of times.", "range(10) repeats the two lines below it ten times."],
});
Object.assign(TERMS, { geometrically: "geometrical", geometric: "geometrical", arithmetically: "arithmetical", arithmetical: "arithmetical", food: "food", doubling: "double", people: "people" });
BOOKS.growth = {
  title: "Why doubling wins", short: "Why doubling wins", author: "Sample Markdown page", chapter: "growth.md", heading: "Why doubling wins",
  paras: [
    { s: [
      { t: "A quantity grows geometrically when each step multiplies it by the same factor.", p: [["multiplies it by the same factor", "If you keep multiplying by the same number, that’s geometric growth."]] },
      { t: "It grows arithmetically when each step adds the same amount.", p: [["adds the same amount", "If you keep adding the same number, that’s arithmetic growth."]] },
    ], a: [["Geometric growth multiplies.", 0], ["Arithmetic growth adds.", 1]] },
    { s: [
      { t: "The gap between the two starts small, which is why it fools people.", p: [["starts small", "At first the two look almost the same, so nobody worries."]] },
      { t: "After three steps, doubling from 1 gives 8, and adding 2 each time gives 7.", p: [["doubling from 1 gives 8", "1, 2, 4, 8."], ["adding 2 each time gives 7", "1, 3, 5, 7. Only one apart."]] },
      { t: "After ten steps, doubling gives 1,024 and adding gives 21.", p: [["doubling gives 1,024 and adding gives 21", "Seven more steps, and the gap has gone from 1 to about a thousand."]] },
    ], a: [["The gap starts too small to notice.", 0], ["After three steps the two are only one apart.", 1], ["After ten steps they’re about a thousand apart.", 2]] },
    { before: "Before you trust a growth claim", type: "li", s: [{ t: "The base. A doubling from a very small start looks like nothing for a long time.", bold: 2, p: [["from a very small start", "Twice almost nothing is still almost nothing, so check where it began."]] }], a: [["Small starting numbers hide fast growth.", 0]] },
    { type: "li", s: [{ t: "The interval. Doubling every year and doubling every decade are both geometric.", bold: 2, p: [["are both geometric", "Both multiply, but one is far faster. Ask how long each step takes."]] }], a: [["The kind of growth doesn’t tell you the speed.", 0]] },
    { type: "li", s: [{ t: "The limit. Real populations run out of food or space, so the curve bends.", bold: 2, p: [["so the curve bends", "Nothing real keeps doubling forever. Growth slows when something runs out."]] }], a: [["Limits stop real growth from doubling forever.", 0]] },
    { before: "Try it", type: "code", s: [
      { t: "people, food = 1, 1", p: [["people, food = 1, 1", "Both start at 1."]] },
      { t: "for step in range(10):", p: [["for step in range(10):", "Do the next two lines ten times."]] },
      { t: "people = people * 2", in: 4, p: [["people = people * 2", "People double at every step."]] },
      { t: "food = food + 2", in: 4, p: [["food = food + 2", "Food goes up by 2 at every step."]] },
      { t: "print(people, food) # 1024 21", p: [["# 1024 21", "The result after ten steps: 1,024 people and 21 food."]] },
    ], a: [["Both begin equal.", 0], ["Ten steps pass.", 1], ["People multiply.", 2], ["Food only adds.", 3], ["People end far ahead.", 4]] },
    { s: [
      { t: "The code never makes people stop.", p: [["never makes people stop", "Nothing in those lines slows the doubling."]] },
      { t: "That is the point Malthus was making: nothing inside the arithmetic holds the number back, so something outside has to.", p: [["nothing inside the arithmetic holds the number back", "The sums alone would run forever,"], ["so something outside has to", "so the brake must come from the real world, like running out of food."]] },
    ], a: [["The sums have no built-in stop.", 0], ["So whatever stops growth must come from outside them.", 1]] },
  ],
};
