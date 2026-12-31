import XCTest
@testable import LibraryIndexing

final class FirstPublishedTests: XCTestCase {

    private func year(_ pages: String..., authors: [String] = []) -> Int? {
        FirstPublished.year(onPages: pages.map {
            "<html><head><title>1500</title></head><body>\($0)</body></html>"
        }, authors: authors)
    }

    func test_theEarliestDateOfTheText() {
        XCTAssertEqual(year("""
            <p>First published in Great Britain in 1962 by Faber</p>
            <p>This edition &#169; 2009</p><p>ISBN 978-0-14-191234-1</p>
            """), 1962)
        XCTAssertEqual(year("<p>Copyright © 1995, 1977 by Alan Sheridan</p>"), 1977)
        XCTAssertEqual(year("""
            <p>Originally published in German as<br/><i>Sein und Zeit</i></p>
            <p>Originally published in 1927. All rights reserved.</p>
            """), 1927)
    }

    func test_yearsOfLivesAndNumbersAreNotDates() {
        XCTAssertEqual(year("""
            <p>Copyright © 2001 The Estate of Virginia Woolf (1882–1941)</p>
            <p>Woolf, Virginia, 1882-1941.</p><p>LCCN 1962012345</p>
            """), 2001)
        XCTAssertEqual(year("<p>© Kafka, Franz, 1883– . Schocken, 1998</p>"), 1998)
    }

    func test_creditsForOtherWorksAreNotTheBooks() {
        XCTAssertEqual(year("""
            <p>Copyright © 1982 by Mary Ann Caws</p><p>All rights reserved</p>
            <p>“A Fan” Copyright 1942 by The Poetry Association</p>
            """), 1982)
        XCTAssertEqual(year("""
            <p>Texts from The Poems are Copyright © 1965 by Harvard</p>
            <p>Copyright © 1984 by Literary Classics. ISBN 0-94-045018-6</p>
            """), 1984)
        XCTAssertEqual(year("""
            <p>Copyright © 2017 by N. K. Jemisin</p>
            <p>Excerpt from <i>The Kingdoms</i> copyright © 2010 by N. K. Jemisin</p>
            <p>ISBN 978-0-316-22924-1</p>
            """, authors: ["Jemisin"]), 2017)
        XCTAssertEqual(year("""
            <p>© 1999 by Carl Feynman. We are grateful for these:</p>
            <p>First published in Physics Teacher, 1969</p>
            """), 1999)
        XCTAssertNil(year("<p>Copyright (C) 2001, 2002 by Michael S. Hart</p>"))
    }

    func test_theOriginalOfATranslation() {
        XCTAssertEqual(year("""
            <p>English translation copyright © 1991 by Ann Smith</p>
            <p>© Éditions Gallimard, 1957</p><p>All rights reserved.</p>
            """), 1957)
        XCTAssertEqual(year("""
            <p>Introduction copyright © 1995 by Ann Smith</p>
            <p>Copyright © 1961 by Percy</p><p>All rights reserved.</p>
            """, authors: ["Percy"]), 1961)
    }

    func test_theCopyrightPageCountsBeforeOthers() {
        XCTAssertEqual(year(
            "<p>The essay was first published in 1951.</p>",
            "<p>Copyright © 1986 by Row</p><p>All rights reserved. Printed in the U.S.A.</p>"
        ), 1986)
    }

    func test_aNoteOnTheAuthorAndTheCopyrightActAreNotTheBooks() {
        XCTAssertEqual(year(
            "<p>His first published novel came out in 1988.</p>", "<p>©1994 TSR, Inc.</p>"
        ), 1994)
        XCTAssertEqual(year(
            "<p>Logos are trademarks of Wizards. ©2007 Wizards.</p>", "<p>©2002 Wizards</p>"
        ), 2002)
        XCTAssertEqual(year("""
            <p>Copyright © Ann Smith 2010. Identified as the author in accordance with
            the Copyright, Designs and Patents Act 1988.</p><p>All rights reserved</p>
            """), 2010)
    }

    func test_theBooksOwnCopyrightAfterTheThanks() {
        XCTAssertEqual(year("""
            <p>Grateful acknowledgment is made for permission to reprint:</p>
            <p>“A Dream” from Poems by Ann Smith. Copyright © 1943 by Ann Smith. Reprinted by permission.</p>
            <p>Copyright © 1973 by Robert Bly</p>
            <p>CARE. Copyright © 1992 by Ann Smith. All rights reserved</p>
            """, authors: ["Smith"]), 1992)
    }

    func test_otherPagesHaveNoYear() {
        XCTAssertNil(year("<p>First Baptist Church of Providence in 1638</p>"))
        XCTAssertNil(year("<p>First Deposition (12 April 1633)</p>"))
        XCTAssertNil(year("<p>the history of copyright (early 1700s)</p>"))
        XCTAssertNil(year("<p>It was first noticed in 1789, in Paris.</p>"))
        XCTAssertNil(year("<p>All rights reserved.</p>"))
    }
}
